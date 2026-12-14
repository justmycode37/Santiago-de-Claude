//! A file on an HTTP server read as if it were local ([`Read`] + [`Seek`]), a block of [`BLOCK`] bytes at a time with
//! range requests: what a cloud-optimised GeoTIFF is made for. The terrain model is 10 GB; the walks read a third of
//! its tiles, and once the heights they read are kept ([`crate::store`]), a new map needs a few tiles more.

use anyhow::{bail, Context, Result};
use std::io::{Read, Seek, SeekFrom};
use std::sync::OnceLock;
use std::time::Duration;

/// Bytes fetched at once (a tile of the terrain model is some 250 kB, and the tiles of a row lie one after the other).
const BLOCK: u64 = 1 << 20;
/// Blocks kept (the decoder goes back to the tile offsets now and then).
const KEEP: usize = 8;
const TRIES: u32 = 4;

fn agent() -> &'static ureq::Agent {
    static A: OnceLock<ureq::Agent> = OnceLock::new();
    A.get_or_init(|| {
        let config = ureq::Agent::config_builder()
            .user_agent("kante-prototype/0.1")
            .http_status_as_error(false)
            .max_redirects(5)
            .timeout_connect(Some(Duration::from_secs(15)))
            .timeout_global(Some(Duration::from_secs(120)))
            .build();
        ureq::Agent::new_with_config(config)
    })
}

/// Bytes `from..to` of `url` (`to` past the end is cut to it); with the file's length.
pub(crate) fn range(url: &str, from: u64, to: u64) -> Result<(Vec<u8>, u64)> {
    let mut last = None;
    for k in 0..TRIES {
        if k > 0 {
            std::thread::sleep(Duration::from_secs(1 << k));
        }
        let resp = match agent().get(url).header("Range", format!("bytes={}-{}", from, to - 1)).call() {
            Ok(r) => r,
            Err(e) => {
                last = Some(anyhow::anyhow!("{url}: {e}"));
                continue;
            }
        };
        let status = resp.status().as_u16();
        if status != 206 {
            // a server that sends the whole file (200) is not read: it would be 10 GB
            last = Some(anyhow::anyhow!("{url}: status {status} to a range request"));
            if (500..600).contains(&status) || status == 429 {
                continue;
            }
            break;
        }
        // "bytes 0-1048575/10110274504"
        let cr = resp.headers().get("content-range").and_then(|v| v.to_str().ok()).unwrap_or("").to_string();
        let total = cr.rsplit('/').next().and_then(|t| t.trim().parse::<u64>().ok());
        let start = cr.strip_prefix("bytes ").and_then(|s| s.split('-').next()).and_then(|s| s.trim().parse::<u64>().ok());
        let (Some(total), Some(start)) = (total, start) else {
            bail!("{url}: no usable Content-Range ({cr:?})");
        };
        if start != from {
            bail!("{url}: asked for bytes from {from}, got from {start}");
        }
        match resp.into_body().with_config().limit((to - from).max(BLOCK) + 1).read_to_vec() {
            Ok(v) if v.len() as u64 == to.min(total) - from => return Ok((v, total)),
            Ok(v) => last = Some(anyhow::anyhow!("{url}: {} bytes where {} were asked for", v.len(), to.min(total) - from)),
            Err(e) => last = Some(anyhow::anyhow!("{url}: {e}")),
        }
    }
    Err(last.unwrap_or_else(|| anyhow::anyhow!("{url}: no answer")))
}

/// `url`, read in ranges.
pub struct Ranges {
    url: String,
    len: u64,
    pos: u64,
    /// (block number, its bytes), the one used last at the end.
    blocks: Vec<(u64, Vec<u8>)>,
}

impl Ranges {
    pub fn open(url: &str) -> Result<Ranges> {
        let (first, len) = range(url, 0, BLOCK).with_context(|| format!("{url}: cannot be read in ranges"))?;
        Ok(Ranges { url: url.to_string(), len, pos: 0, blocks: vec![(0, first)] })
    }

    pub fn len(&self) -> u64 {
        self.len
    }

    pub fn is_empty(&self) -> bool {
        self.len == 0
    }

    fn block(&mut self, b: u64) -> std::io::Result<&[u8]> {
        if let Some(i) = self.blocks.iter().position(|x| x.0 == b) {
            let x = self.blocks.remove(i);
            self.blocks.push(x);
        } else {
            let from = b * BLOCK;
            let (v, len) = range(&self.url, from, (from + BLOCK).min(self.len)).map_err(|e| std::io::Error::other(format!("{e:#}")))?;
            if len != self.len {
                return Err(std::io::Error::other(format!("{}: the file changed while it was read ({} bytes, then {len})", self.url, self.len)));
            }
            if self.blocks.len() >= KEEP {
                self.blocks.remove(0);
            }
            self.blocks.push((b, v));
        }
        Ok(&self.blocks.last().expect("just pushed").1)
    }
}

impl Read for Ranges {
    fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
        if self.pos >= self.len || buf.is_empty() {
            return Ok(0);
        }
        let (b, at) = (self.pos / BLOCK, (self.pos % BLOCK) as usize);
        let block = self.block(b)?;
        let n = (block.len() - at).min(buf.len());
        buf[..n].copy_from_slice(&block[at..at + n]);
        self.pos += n as u64;
        Ok(n)
    }
}

impl Seek for Ranges {
    fn seek(&mut self, to: SeekFrom) -> std::io::Result<u64> {
        let p = match to {
            SeekFrom::Start(p) => Some(p),
            SeekFrom::End(d) => self.len.checked_add_signed(d),
            SeekFrom::Current(d) => self.pos.checked_add_signed(d),
        };
        let p = p.ok_or_else(|| std::io::Error::new(std::io::ErrorKind::InvalidInput, "seek before the start"))?;
        self.pos = p;
        Ok(p)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{BufRead, BufReader, Write};

    /// A server of `body` answering range requests (one connection after another), on a free port.
    fn serve(body: Vec<u8>) -> String {
        let l = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let port = l.local_addr().unwrap().port();
        std::thread::spawn(move || {
            for s in l.incoming() {
                let Ok(mut s) = s else { continue };
                let mut r = BufReader::new(s.try_clone().unwrap());
                let mut range = None;
                loop {
                    let mut line = String::new();
                    if r.read_line(&mut line).unwrap_or(0) == 0 || line == "\r\n" {
                        break;
                    }
                    if let Some(v) = line.to_ascii_lowercase().strip_prefix("range: bytes=") {
                        let (a, b) = v.trim().split_once('-').unwrap();
                        range = Some((a.parse::<usize>().unwrap(), b.parse::<usize>().unwrap()));
                    }
                }
                let (a, b) = range.unwrap();
                let b = b.min(body.len() - 1);
                let part = &body[a..=b];
                let head = format!("HTTP/1.1 206 Partial Content\r\nContent-Range: bytes {a}-{b}/{}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n", body.len(), part.len());
                let _ = s.write_all(head.as_bytes());
                let _ = s.write_all(part);
            }
        });
        format!("http://127.0.0.1:{port}/dem.tif")
    }

    #[test]
    fn reads_and_seeks_across_blocks() {
        let body: Vec<u8> = (0..(BLOCK as usize * 2 + 1000)).map(|i| (i * 7 % 251) as u8).collect();
        let mut r = Ranges::open(&serve(body.clone())).unwrap();
        assert_eq!(r.len(), body.len() as u64);
        // across the end of the first block
        r.seek(SeekFrom::Start(BLOCK - 10)).unwrap();
        let mut buf = vec![0u8; 30];
        r.read_exact(&mut buf).unwrap();
        assert_eq!(buf, body[BLOCK as usize - 10..BLOCK as usize + 20]);
        // the end
        r.seek(SeekFrom::End(-5)).unwrap();
        let mut rest = Vec::new();
        r.read_to_end(&mut rest).unwrap();
        assert_eq!(rest, body[body.len() - 5..]);
    }
}
