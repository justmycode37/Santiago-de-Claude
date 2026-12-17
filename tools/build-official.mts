// Official (non-OSM) open data builders: Bern (data/official-places.json) and --ch (data/ch/official-ch.json).
// Usage: node tools/build-official.mts [--ch] [out]
import { writeFileSync, mkdtempSync, rmSync, mkdirSync, statSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, dirname } from "node:path";
import { DatabaseSync } from "node:sqlite";
import assert from "node:assert/strict";
import {
  BERN, CH_WIDE, FEE_FREE, FEE_NOT_FREE, FEE_PAID,
  atlasCsv, get, gpkgXY, groupBy, inBox, lv95ToWgs, metres, readCsv, unzip,
} from "./lib.mts";

const ch = process.argv.includes("--ch");
const OUT = process.argv.slice(2).find((a) => a !== "--ch") ?? (ch ? "data/ch/official-ch.json" : "data/official-places.json");
const TERMS_OPEN = "opendata.swiss terms_open (https://opendata.swiss/terms-of-use#terms_open)";
const TERMS_BY = "opendata.swiss terms_by: free use, source must be cited (https://opendata.swiss/terms-of-use#terms_by)";
const CC_BY = "CC BY 4.0 (https://creativecommons.org/licenses/by/4.0/)";

type R = Record<string, any>;
type LvCheck = [lat: number, lon: number, e: number, n: number];
interface SourceRecord { key: string; name: string; url: string | null; licence: string | null; count: number; fetched_ok: boolean; error?: string }

const isBlank = (v: unknown, extra = false) =>
  v == null || (typeof v === "string" && (extra ? ["", "-", "n.a.", "unbekannt"] : ["", "-"]).includes(v.trim()));
const pick = <T,>(extra: boolean, ...vs: T[]) => vs.find((v) => !isBlank(v, extra)) ?? null;
const join_ = (extra: boolean, sep: string, ...vs: unknown[]) => vs.filter((v) => !isBlank(v, extra)).join(sep) || null;

async function arcgisPages(baseQueryUrl: string): Promise<R[]> {
  const feats: R[] = [];
  for (let off = 0; ; off += 1000) {
    const fc = await get<{ features: R[] }>(`${baseQueryUrl}&outFields=*&outSR=4326&f=geojson&resultOffset=${off}&resultRecordCount=1000`);
    feats.push(...fc.features);
    if (fc.features.length < 1000) break;
  }
  return feats;
}

async function gpkgRows(url: string, table: string, checkSrs = false) {
  const dir = mkdtempSync(join(tmpdir(), "gpkg-")), file = join(dir, "x.gpkg");
  try {
    writeFileSync(file, unzip(await get(url, "buf"), (n) => n.endsWith(".gpkg")));
    const db = new DatabaseSync(file, { readOnly: true });
    let col = "geometry";
    if (checkSrs) {
      const m = db.prepare("select column_name, srs_id from gpkg_geometry_columns where table_name = ?").get(table) as {
        column_name: string; srs_id: number;
      };
      assert.equal(m.srs_id, 2056, `${table}: unexpected SRS ${m.srs_id}`);
      col = m.column_name;
    }
    const rows = db.prepare(`select * from "${table}"`).all().map((row: R) => {
      const { [col]: g, ...props } = row, [e, n] = gpkgXY(Buffer.from(g as Uint8Array)), [lon, lat] = lv95ToWgs(e, n);
      return { lat, lon, lv95: [e, n] as [number, number], props };
    });
    db.close();
    return rows;
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

async function sbbFetch<T>(
  id: string, defaultLicence: string, mapRow: (r: R, lat: number, lon: number, nid: string) => T | null,
  idOf: (r: R) => any, group?: (rows: R[]) => R[],
) {
  const base = `https://data.sbb.ch/api/explore/v2.1/catalog/datasets/${id}`;
  const [meta, rows] = await Promise.all([get<R>(base), get<R[]>(`${base}/exports/json`)]);
  const seen: Record<string, number> = {}, items: (T | null)[] = [];
  for (const r of group ? group(rows) : rows) {
    if (!r.geopos) continue;
    const [lat, lon] = r.geopos.lat < r.geopos.lon ? [r.geopos.lon, r.geopos.lat] : [r.geopos.lat, r.geopos.lon];
    const rawId = String(idOf(r) ?? "x"), n = (seen[rawId] = (seen[rawId] ?? 0) + 1);
    items.push(mapRow(r, lat, lon, n > 1 ? `${rawId}#${n}` : rawId));
  }
  return {
    key: `sbb.${id}`, name: `SBB data.sbb.ch: ${meta.metas.default.title}`,
    url: `${base}/exports/json`, licence: meta.metas.default.license ?? defaultLicence, items,
  };
}

async function runSources<T>(
  defs: { key: string; run: () => Promise<{ key?: string; name: string; url: string; licence: string; items: (T | null)[] }> }[],
) {
  const sources: SourceRecord[] = [], items: T[] = [];
  for (const s of defs) {
    try {
      const r = await s.run(), ok = r.items.filter(Boolean) as T[], key = r.key ?? s.key;
      sources.push({ key, name: r.name, url: r.url, licence: r.licence, count: ok.length, fetched_ok: true });
      items.push(...ok);
      console.log(`${key}: ${ok.length}`);
    } catch (e) {
      const error = (e as Error).message;
      sources.push({ key: s.key, name: s.key, url: null, licence: null, count: 0, fetched_ok: false, error });
      console.error(`FAILED ${s.key}: ${error}`);
    }
  }
  return { sources, items };
}

function checkLv95(pts: LvCheck[]) {
  const worst = pts.length
    ? Math.max(...pts.map(([lat, lon, e, n]) => {
        const [lo, la] = lv95ToWgs(e, n);
        return metres({ lat, lon }, { lat: la, lon: lo });
      }))
    : Infinity;
  assert(pts.length > 100 && worst < 5, `LV95 check: ${pts.length} pts, worst ${worst} m`);
  return worst;
}

if (ch) await swiss();
else await bern();

async function bern() {
  const pk = <T,>(...vs: T[]) => pick(false, ...vs), jn = (sep: string, ...vs: unknown[]) => join_(false, sep, ...vs);
  const web = (u: string | null | undefined) => (isBlank(u) ? null : /^https?:/.test(u!) ? u! : `https://${u!.replace(/^www,/, "www.")}`);
  const flags = (r: R, labels: Record<string, string>) =>
    Object.entries(labels).map(([k, l]) => `${l}: ${r[k] === 1 ? "Ja" : r[k] === 0 ? "Nein" : null}`).join("; ");
  const addr = (r: R) => jn(", ", r.adresse ?? r.lokalisat, jn(" ", r.plz, r.ortschaft));
  const item = (source: string, id: string | number | null, lat: number, lon: number, f: R) => ({
    id: `${source}/${id}`, source, lat: +lat.toFixed(7), lon: +lon.toFixed(7), category: f.category as string,
    name: f.name ?? null, address: f.address ?? null, opening_hours: f.opening_hours ?? null,
    wheelchair_or_accessibility: f.access ?? null, phone: f.phone ?? null, website: f.website ?? null,
    email: f.email ?? null, description: f.description ?? null, geometry_type: f.geometry_type ?? "Point", props: f.props as R,
  });

  function center(g: { type: string; coordinates: any }): [number, number] {
    const rings = g.type === "Polygon" ? [g.coordinates[0]] : g.type === "MultiPolygon" ? g.coordinates.map((p: any) => p[0]) : null;
    if (rings) {
      let a = 0, cx = 0, cy = 0;
      for (const r of rings) {
        for (let i = 0; i < r.length - 1; i++) {
          const [x0, y0] = r[i], [x1, y1] = r[i + 1], k = x0 * y1 - x1 * y0;
          a += k;
          cx += (x0 + x1) * k;
          cy += (y0 + y1) * k;
        }
      }
      if (a) return [cx / (3 * a), cy / (3 * a)];
    }
    const flat: number[] = g.type === "Point" ? g.coordinates : g.coordinates.flat(3);
    let sx = 0, sy = 0;
    for (let i = 0; i < flat.length; i += 2) {
      sx += flat[i];
      sy += flat[i + 1];
    }
    return [sx / (flat.length / 2), sy / (flat.length / 2)];
  }
  function bboxOf(g: { coordinates: any }) {
    const c = JSON.stringify(g.coordinates).match(/-?\d+(\.\d+)?(e-?\d+)?/g)!.map(Number);
    const xs = c.filter((_, i) => i % 2 === 0), ys = c.filter((_, i) => i % 2 === 1);
    return [Math.min(...xs), Math.min(...ys), Math.max(...xs), Math.max(...ys)];
  }

  const CITY = [
    "Sportanlagen:0:sports Spielplaetze:0:playground Schwimmbaeder:0:swimming_pool Kunsteisbahnen:0:ice_rink",
    "Touristeninformation:0:tourist_info Quartierangebote:0:community_centre Maerkte:0:market Velopumpenstandorte:0:bicycle_pump",
    "Velomiete:0:bicycle_rental Schlauchautomate:0:bicycle_tube_vending Parkanlagen:1:park Kindertagesstaetten:0:childcare",
    "Infostaende_und_Kastanienkioske:0:info_stand_kiosk Abfallsammelstellen:0:recycling OekoInfoMobil:0:recycling_mobile",
    "Akustische_Uebergangssignale:0:acoustic_crossing_signal Taktil_visuelle_Markierungen:1:tactile_paving Haltestellen:0:transit_stop",
    "Bahnhoefe:0:railway_station Parkplaetze_oeffentlich:5:disabled_parking Parkplaetze_oeffentlich:4:bicycle_station",
    "Parkplaetze_oeffentlich:3:bicycle_parking Parkplaetze_oeffentlich:2:taxi Parkplaetze_oeffentlich:6:car_sharing",
    "Parkplaetze_oeffentlich:7:ev_parking Parkhaeuser:0:parking_garage Stadtverwaltungen:0:city_office Kantonsverwaltungen:0:cantonal_office",
    "Bundesverwaltungen:0:federal_office Stimmlokale:0:polling_station Kindesschutz:0:child_protection Kinderangebote:0:children_services",
    "Jugendangebote:0:youth_services Kindergaerten:0:kindergarten Volksschulen:0:school Mittelschulen:0:secondary_school",
    "Berufsschulen:0:vocational_school Hochschulen:0:university Sehenswuerdigkeiten:0:attraction Kunst_im_oeffentlichen_Raum:0:public_art",
    "Messegelaende:0:exhibition_centre Friedhoefe:1:cemetery Krematorium:0:crematorium Familiengaerten:1:allotments",
  ].join(" ").split(" ").map((s) => {
    const [svc, l, cat] = s.split(":");
    return [svc, Number(l), cat] as [string, number, string];
  });
  const HOURS = /\b\d{1,2}[.:]\d{2}\s*(-|–|bis)\s*\d{1,2}[.:]?\d{0,2}|\b(Mo|Di|Mi|Do|Fr|Sa|So)[a-z]*\b.*\d/, lvCheck: LvCheck[] = [];

  async function city([svc, layer, category]: [string, number, string]) {
    const base = `https://map.bern.ch/arcgis/rest/services/Geoportal/${svc}/MapServer/${layer}`;
    const meta = await get<{ name: string; copyrightText?: string }>(`${base}?f=json`), key = `stadtbern.${meta.name}`, items = [];
    const env = `${BERN.W},${BERN.S},${BERN.E},${BERN.N}`;
    const q = `${base}/query?where=1%3D1&geometry=${env}&geometryType=esriGeometryEnvelope&inSR=4326&spatialRel=esriSpatialRelIntersects`;
    for (const f of await arcgisPages(q)) {
      if (!f.geometry) continue;
      const p: R = f.properties, g = (k: string) => p[Object.keys(p).find((x) => x.toLowerCase() === k.toLowerCase()) as string];
      const [lon, lat] = center(f.geometry);
      if (!inBox({ lat, lon }, BERN)) continue;
      const h = pk(g("H_coord"), g("Hkoord")), v = pk(g("V_coord"), g("Vkoord"));
      if (f.geometry.type === "Point" && h > 2e6) lvCheck.push([lat, lon, h, v]);
      const numName = g("Nummer") != null ? `${meta.name.replace(/_/g, " ")} ${g("Nummer")}` : null;
      const divH = ["Divattr1", "Divattr2", "Divattr3", "Divattr4"].map(g).find((x) => typeof x === "string" && HOURS.test(x));
      items.push(item(key, pk(g("Objectid"), f.id), lat, lon, {
        category,
        name: pk(g("Punktname"), g("Name"), g("Name_grundflaeche"), g("Werktitel"), g("Gebaeudename"), numName, g("Art_beschrieb"), g("Rubrik_Desc")),
        address: jn(", ", jn(" ", g("Strasse"), g("Hausnummer")), jn(" ", g("PLZ"), g("Ort"))),
        opening_hours: pk(g("Haltezeiten"), divH),
        access: jn("; ", g("Zugang_hindernisfrei_Desc"), g("Zugang_Bemerkung")),
        phone: pk(g("Telefon")), email: pk(g("Email")), website: pk(g("URL"), g("Url1"), g("Spaziergang_URL")),
        description: pk(g("Beschrieb"), g("Kurztext"), g("Material"), g("Art_beschrieb"), g("Flaeche_art_beschrieb")),
        geometry_type: f.geometry.type, props: f.geometry.type === "Point" ? p : { ...p, geometry_bbox: bboxOf(f.geometry) },
      }));
    }
    return {
      key, name: `Stadt Bern geoportal: ${svc}${layer ? ` / ${meta.name}` : ""}`,
      url: `${base}/query`, licence: `${TERMS_OPEN}; © ${meta.copyrightText || "Geodaten Stadt Bern"}`, items,
    };
  }

  function canton(code: string, table: string, name: string, map: (r: R) => R) {
    const key = `kantonbern.${table.replace(/_vw$/, "")}`;
    const url = `https://geofiles.be.ch/geoportal/pub/download/${code}/${code.toLowerCase()}.gpkg.zip`;
    return {
      key,
      run: async () => ({
        name, url, licence: `${TERMS_OPEN}; terms_of_use_de.pdf inside the zip`,
        items: (await gpkgRows(url, `geodb.${table}`)).filter((r) => inBox(r, BERN)).map(({ lat, lon, lv95, props }) => {
          if (props.lat_deg) lvCheck.push([props.lat_deg, props.long_deg, ...lv95]);
          return item(key, props.objectid, lat, lon, { ...map(props), props: { ...props, lv95 } });
        }),
      }),
    };
  }
  const sbb = (id: string, idOf: (r: R) => any, f: (r: R) => R, group?: (rows: R[]) => R[]) => ({
    key: `sbb.${id}`,
    run: () => sbbFetch(
      id, "not stated on dataset (portal licence https://data.sbb.ch/page/licence)",
      (r, lat, lon, nid) => (inBox({ lat, lon }, BERN) ? item(`sbb.${id}`, nid, lat, lon, { ...f(r), props: r }) : null),
      idOf, group,
    ),
  });
  const ilv: [string, string, Record<string, string>][] = [
    ["ilv_stoalter_vw", "elderly_care", { altersheim: "Alters-/Pflegeheim", tagestbeta: "Tagesstätte", wohnmitdl: "Wohnen mit Dienstleistungen" }],
    ["ilv_stoerwb_vw", "disability_services", { tagstemb: "Tagesstätte", werkstemb: "Werkstätte", wheimemb: "Wohnheim" }],
  ];

  const { sources, items } = await runSources([
    ...CITY.map((c) => ({ key: `stadtbern.${c[0]}/${c[1]}`, run: () => city(c) })),
    canton("AEDSTO", "aedsto_aedsto_vw", "Kanton Bern AED-Standorte (AEDSTO)", (r) => ({
      category: "aed", name: r.titel, address: addr(r), phone: r.telefon, description: r.beschreib, opening_hours: jn(": ", r.zugzeit, r.zugang),
    })),
    canton("SPITAL", "spital_spitklin_vw", "Kanton Bern Spitäler und Kliniken (SPITAL)", (r) => ({
      category: "hospital", name: pk(r.bez_sto, r.bez_firma), address: addr(r), website: web(r.url),
      description: jn("; ", r.bez_firma, flags(r, { akut: "Akutspital", geburt: "Geburtshilfe", psychklin: "Psychiatrische Klinik", rehaklin: "Rehaklinik" })),
    })),
    ...ilv.map(([t, cat, labels]) => canton("ILV", t, `Kanton Bern ILV / ${t}`, (r) => ({
      category: cat, name: r.iname, address: addr(r), phone: r.telefon, email: r.email, website: web(r.url),
      description: jn("; ", r.trname && `Träger: ${r.trname}`, flags(r, labels)),
    }))),
    sbb("wifistation", (r) => r.bpuic, (r) => ({ category: "wifi", name: `SBB Wifi@Station ${r.standort}` })),
    sbb("billetautomat", (r) => r.id_automat, (r) => ({
      category: "ticket_machine", name: `Billetautomat ${r.bps_name}`, description: jn("; ", r.typ_text, r.eigentumer, r.sprache),
    })),
    sbb("billetentwerter", (r) => r.ipid, (r) => ({
      category: "ticket_validator", name: `Billetentwerter ${r.bps_name}`, description: jn("; ", r.befestigungsart, r.bemerkung),
    })),
    sbb("haltestelle-wartehallen", (r) => r.globalid ?? r.sloid, (r) => ({
      category: "waiting_room", name: jn(" ", r.gebaudename, r.bezeichnung_offiziell),
      address: jn(", ", r.strasse, jn(" ", r.plz, r.ort)), description: jn("; ", r.gebaudetyp, r.status),
    })),
    sbb("sektortafel", (r) => r.fid, (r) => ({
      category: "platform_sector_sign", description: r.montage_an,
      name: `${r.bps_name} Gleis ${r.kundengleisnummer ?? "?"} Sektor ${jn("/", r.sektor_vorderseite, r.sektor_ruckseiter)}`,
    })),
    sbb("12093_lautsprecher-akkustikbox", (r) => r.uuid, (r) => ({
      category: "acoustic_info_box", name: `${r.typ_auswahl} ${r.bps_name}`, description: jn("; ", r.montage_an, r.bemerkung),
    })),
    sbb("haltestelle-visuell-taktile-sicherheitslinie", (r) => r.sloid ?? r.bpuic, (r) => ({
      category: "tactile_safety_line", name: r.bezeichnung_offiziell, description: r.bemerkungen,
      access: `visuell-taktile Sicherheitslinie (Stand 01.01.2018): ${r.tsli_am_01_01_2018}`,
    })),
    sbb(
      "mobiliar-im-bahnhof", (r) => r.bpuic,
      (r) => ({
        category: "station_inventory", name: `${r.bezeichnung_offiziell} (SBB station furniture)`,
        description: Object.entries(r.inventory as Record<string, number>).map(([k, v]) => `${k}: ${v}`).join("; "),
      }),
      (rows) => [...groupBy(rows, (r) => String(r.bpuic)).values()].map((rs) => ({
        bpuic: rs[0].bpuic, bezeichnung_offiziell: rs[0].bezeichnung_offiziell, geopos: rs[0].geopos, rows: rs,
        inventory: Object.fromEntries(
          [...groupBy(rs, (r) => String(r.bezeichnung))].map(([k, v]) => [k, v.reduce((s, r) => s + (r.flame2 ?? 0), 0)]),
        ),
      })),
    ),
    {
      key: "velospot",
      run: async () => {
        const base = "https://api.mobidata-bw.de/sharing/gbfs/v3/velospot_ch";
        const [info, status] = await Promise.all([get<R>(`${base}/station_information`), get<R>(`${base}/station_status`)]);
        const st = new Map((status.data.stations as R[]).map((s) => [s.station_id, s]));
        return {
          name: "Velospot GBFS 3.0 via MobiData BW", url: `${base}/gbfs`, licence: "not stated in the feed",
          items: (info.data.stations as R[]).filter((s) => inBox(s as { lat: number; lon: number }, BERN)).map((s) => {
            const title: string | undefined = s.name?.[0]?.text;
            return item("velospot", s.station_id, s.lat, s.lon, {
              category: "bike_share", name: title?.replace(/^Open from \S+ to \S+ - /, ""),
              opening_hours: title?.match(/^Open from (\S+) to (\S+) - /)?.slice(1).join("-") ?? null,
              address: jn(", ", s.address, s.post_code), website: s.rental_uris?.web,
              description: jn("; ", s.capacity != null && `capacity ${s.capacity}`, s.is_virtual_station && "virtual station (no dock)"),
              props: { ...s, status_snapshot: st.get(s.station_id) ?? null, status_last_updated: status.last_updated },
            });
          }),
        };
      },
    },
  ]);

  assert.equal(new Set(items.map((i) => i.id)).size, items.length, "ids unique");
  for (const i of items) assert(Number.isFinite(i.lat) && Number.isFinite(i.lon) && inBox(i, BERN), `bad coords ${i.id}`);
  const worst = checkLv95(lvCheck), bhf = items.find((i) => i.source === "stadtbern.Bahnhof" && i.name === "Bern");
  if (bhf) assert(metres(bhf, { lat: 46.949, lon: 7.4392 }) < 150, "Bern Bahnhof position");
  writeFileSync(OUT, JSON.stringify({ generated: new Date().toISOString(), sources, items }));
  const okCount = sources.filter((s) => s.fetched_ok).length;
  console.log(`wrote ${OUT}: ${items.length} items from ${okCount}/${sources.length} sources; LV95 worst ${worst.toFixed(2)} m`);
}

async function swiss() {
  const TODAY = new Date().toISOString().slice(0, 10);
  const pk = <T,>(...vs: T[]) => pick(true, ...vs), jn = (sep: string, ...vs: unknown[]) => join_(true, sep, ...vs);
  const clean = (v: unknown) =>
    isBlank(v, true) ? null : String(v).replace(/<br\s*\/?>/gi, "; ").replace(/<[^>]+>/g, "").replace(/\s+/g, " ").trim() || null;
  const web = (u: string | null | undefined) =>
    isBlank(u, true) ? null : /^https?:/.test(u!) ? u!.replace("https://https://", "https://") : `https://${u!.trim()}`;
  function plzOrt(s: unknown) {
    const m = clean(s)?.match(/(?:^|[\s,])(\d{4})\s+([^\d,]+)$/);
    return m ? { postcode: m[1], city: m[2].trim() } : {};
  }
  const PRICE = /(?:CHF|SFr\.?|Fr\.)\s*\d+(?:[.,]\d+)?(?:\.?[-–]+)?|\d+(?:[.,]\d+)?\s*(?:CHF|Fr\.|Rp\.?|Franken)(?!\w)/i;
  function feeOf(raw: unknown) {
    const t = clean(raw);
    if (!t) return { fee: null, paid: null as "free" | "paid" | null, price: null };
    const paid = (FEE_FREE.test(t.replace(FEE_NOT_FREE, "")) ? "free" : FEE_PAID.test(t) ? "paid" : null) as "free" | "paid" | null;
    return { fee: t, paid, price: t.match(PRICE)?.[0] ?? null };
  }
  const feeChecks: [string | null, string | null, (string | null)?][] = [
    ["Gebührenfrei", "free", null], ["Fr. 1.-, Eurokey Gratis", "paid"], ["Gebühr Fr. 1.--. Pissoir gratis.", "paid"],
    ["Rollstuhlgängiges-WC Fr. 1.--, Eurokey oder Kreditkartenzahlung möglich, Multifunktions-WC kostenlos benutzbar", "free", "Fr. 1.--"],
    ["Behinderten- und Familienmodul 1 Franken", "paid", "1 Franken"], ["kostenpflichtig", "paid"],
    ["Gratuit de 8h à 20h, payant de 20h à 8h", "free"], ["CHF 0.50", "paid", "CHF 0.50"], [null, null, null],
  ];
  for (const [s, paid, price] of feeChecks) {
    const f = feeOf(s);
    assert.equal(f.paid, paid, String(s));
    if (price !== undefined) assert.equal(f.price, price, String(s));
  }
  assert.deepEqual(plzOrt("26 route de chêne 1207 genève"), { postcode: "1207", city: "genève" });

  const PRIVATE = new Set(
    ("editor vorname name mobile ccmail name_verantw_person vorname_verantw_person "
      + "CODE_DEBLOQUAGE_BOITIER TYPE_DEBLOQUAGE_BOITIER TELEPHONE_CONTACT TELEPHONE_ENTREPRISE telefon_aed").split(" "),
  );
  const DROP_KEYS = new Set(["geo_shape", "geometry", "geo_point_2d", "geopos", "gx_media_links"]);
  const trim = (p: R, keepName = false) => Object.fromEntries(
    Object.entries(p)
      .filter(([k, v]) => !((PRIVATE.has(k) && !(keepName && k === "name")) || isBlank(v, true) || DROP_KEYS.has(k)))
      .map(([k, v]) => [k, typeof v === "string" && v.length > 300 ? `${v.slice(0, 300)}…` : v]),
  );
  const YN: Record<string, string> = { yes: "yes", limited: "limited", no: "no" };
  let dropped = 0;

  function item(source: string, nativeId: string | number, lat: number | undefined, lon: number | undefined, f: R) {
    if (!Number.isFinite(lat) || !Number.isFinite(lon) || !inBox({ lat: lat!, lon: lon! }, CH_WIDE)) {
      dropped++;
      return null;
    }
    const { fee, paid, price } = f.category === "toilets" || f.category === "shower"
      ? feeOf(f.fee) : { fee: clean(f.fee), paid: null, price: null };
    const pc = plzOrt(f.address);
    return {
      id: `${source}/${nativeId}`, source, category: f.category as string, lat: +lat!.toFixed(6), lon: +lon!.toFixed(6),
      name: clean(f.name), address: clean(f.address), postcode: f.postcode != null ? String(f.postcode) : pc.postcode ?? null,
      city: clean(f.city) ?? pc.city ?? null, canton: (f.canton ?? null) as string | null, opening_hours: clean(f.opening_hours),
      fee, paid, price, wheelchair: YN[f.wheelchair] ?? null, phone: clean(f.phone), website: web(f.website), props: f.props as R,
    };
  }
  type ChItem = NonNullable<ReturnType<typeof item>>;

  const lvCheck: LvCheck[] = [], ll = (r: R): { lat?: number; lon?: number } => r.geo_point_2d ?? r.koordinaten ?? {};
  const zhWfs = async (svc: string, layer: string) => (await get<{ features: R[] }>(
    `https://www.ogd.stadt-zuerich.ch/wfs/geoportal/${svc}`
      + `?service=WFS&version=1.1.0&request=GetFeature&outputFormat=GeoJSON&srsName=EPSG:4326&typename=${layer}`,
  )).features.filter((f) => f.geometry);
  const src = (key: string, name: string, url: string, licence: string, load: (u: string) => Promise<(ChItem | null)[]>) =>
    ({ key, run: async () => ({ name, url, licence, items: await load(url) }) });
  const sitgSrc = (svc: string, key: string, name: string, map: (p: R) => R) => src(
    key, name, `https://vector.sitg.ge.ch/arcgis/rest/services/${svc}/MapServer/0`, TERMS_OPEN,
    async (u) => (await arcgisPages(`${u}/query?where=1%3D1`)).filter((f) => f.geometry).map(({ geometry: g, properties: p }) =>
      item(key, p.ID_LOM ?? p.OBJECTID, g.coordinates[1], g.coordinates[0], { canton: "GE", ...map(p), props: trim(p) }),
    ),
  );
  const sbbSrc = (id: string, category: string, idOf: (r: R) => any, f: (r: R) => R) => ({
    key: `sbb.${id}`,
    run: () => sbbFetch(
      id, "https://data.sbb.ch/page/licence",
      (r, lat, lon, nid) => item(`sbb.${id}`, nid, lat, lon, { category, ...f(r), props: trim(r) }), idOf,
    ),
  });
  const odsSrc = (
    key: string, host: string, ds: string, name: string, licence: string,
    map: (r: R, i: number) => ChItem | null, filter?: (r: R) => boolean,
  ) => src(key, name, `https://${host}/explore/dataset/${ds}/`, licence, async () => {
    const rows = await get<R[]>(`https://${host}/api/v2/catalog/datasets/${ds}/exports/json`);
    return (filter ? rows.filter(filter) : rows).map(map);
  });
  const gpkgSrc = (
    key: string, name: string, url: string, table: string,
    map: (rows: Awaited<ReturnType<typeof gpkgRows>>) => (ChItem | null)[],
  ) => src(key, name, url, TERMS_OPEN, async (u) => map(await gpkgRows(u, table, true)));

  const { sources, items } = await runSources<ChItem>([
    src(
      "atlas.toilet", "ATLAS toilets (BAV/SBB), valid today", "https://opentransportdata.swiss/de/dataset/toilet-v2",
      "opentransportdata.swiss terms of use (free, attribution)",
      async () => {
        const valid = (r: R) => r.validFrom <= TODAY && r.validTo >= TODAY;
        const WC: Record<string, string> = { YES: "yes", NO: "no", PARTIALLY: "limited" };
        const sp = new Map(readCsv(await atlasCsv("service-point.csv")).filter(valid).map((r) => [r.sloid, r]));
        for (const p of [...sp.values()].filter((p) => p.isoCountryCode === "CH" && p.lv95East).slice(0, 2000)) {
          lvCheck.push([+p.wgs84North, +p.wgs84East, +p.lv95East, +p.lv95North]);
        }
        return readCsv(await atlasCsv("actual-date-toilet.csv"))
          .filter((r) => valid(r) && !/keine? (toilette|wc)/i.test(r.additionalInformation))
          .map((r) => {
            const p = sp.get(r.parentSloidServicePoint);
            if (!p) return null;
            return item("atlas.toilet", r.sloid, +p.wgs84North, +p.wgs84East, {
              category: "toilets", name: `${p.designationOfficial} – ${r.designation}`,
              city: pk(p.localityName, p.municipalityName), canton: pk(p.cantonAbbreviation), wheelchair: WC[r.wheelchairToilet],
              props: trim({ ...r, operator: p.businessOrganisationDescriptionDe, position_note: "station centre, ATLAS has no toilet coordinates" }),
            });
          });
      },
    ),
    src("zh.zueriwc", "Stadt Zürich: Züri WC", "https://www.ogd.stadt-zuerich.ch/wfs/geoportal/Zueri_WC", TERMS_OPEN, async () => {
      const ls = ["poi_zueriwc_view", "poi_zueriwc_rs_view", "poi_zueriwc_mobil_view", "poi_zueriwc_mobil_rs_view"];
      return (await Promise.all(ls.map((l) => zhWfs("Zueri_WC", l)))).flat().map(({ geometry: g, properties: p }) =>
        item("zh.zueriwc", p.poi_id, g.coordinates[1], g.coordinates[0], {
          category: "toilets", name: jn(" – ", p.name, p.namenzus), address: p.adresse, postcode: p.plz,
          city: p.ort ?? "Zürich", canton: "ZH", phone: p.tel, website: p.www, opening_hours: pk(p.oeffnungsz, p.bemerkung),
          fee: pk(p.gebuehren, /gebühr|kostenlos|fr\.\s*\d/i.test(p.bemerkung ?? "") ? p.bemerkung : null),
          wheelchair: /nicht rollstuhlgängig/.test(p.kategorie) ? "no"
            : /\(rollstuhlgängig\)/.test(p.kategorie) ? (/erschwert/i.test(p.bemerkung ?? "") ? "limited" : "yes") : null,
          props: trim(Object.fromEntries(Object.entries(p).filter(([k]) => !k.startsWith("oeffnungszeiten_")))),
        }),
      );
    }),
    odsSrc(
      "bs.wc", "data.bs.ch", "100031", "Kanton Basel-Stadt: Sanitäre Anlagen", CC_BY,
      (r) => item("bs.wc", r.id, ll(r).lat, ll(r).lon, {
        category: r.typ === "Dusche" ? "shower" : "toilets", name: r.bezeichnung, address: r.strasse,
        postcode: r.plz, city: r.ort, canton: "BS", fee: r.gebuehr, website: r.link, props: trim(r),
        wheelchair: r.typ === "rollstuhlgängig" ? "yes" : /nicht rollstuhlgängig|Pissoir/.test(r.typ) ? "no" : null,
        opening_hours: r.status === "saisonal geschlossen" ? "saisonal geschlossen" : null,
      }),
      (r) => r.status !== "geschlossen",
    ),
    sitgSrc("VDG_WC_PUBLIC", "ge.wc", "Ville de Genève: WC publics (SITG)", (p) => ({
      category: "toilets", name: p.INTITULE, address: p.ADRESSE, city: "Genève",
      fee: /gratuit|payant/i.test(p.REMARQUES ?? "") ? p.REMARQUES : null,
      opening_hours: jn("; ", p.OUVERTURE, /ouvert|h\b|\dh/i.test(p.REMARQUES ?? "") ? p.REMARQUES : null),
      wheelchair: /Handicap/.test(p.USAGER ?? "") ? "yes" : p.USAGER ? "no" : null,
    })),
    gpkgSrc(
      "lu.wc", "Stadt Luzern: WC-Anlagen",
      "https://map.stadtluzern.ch/ogd/ogddownload/gis/toilette/toilette/toilette_gpkg.zip", "TOILETTE",
      (rows) => rows.filter((r) => r.props.IN_BETRIEB === 1).map(({ lat, lon, lv95, props: p }) =>
        item("lu.wc", p.GlobalID.replace(/[{}]/g, ""), lat, lon, {
          category: "toilets", name: p.NAME, postcode: p.PLZ, city: "Luzern", canton: "LU",
          wheelchair: p.HINDERNISFREI === 1 ? "yes" : p.HINDERNISFREI === 0 ? "no" : null,
          props: trim({ ...p, lv95: lv95.map((v) => +v.toFixed(1)) }),
        }),
      ),
    ),
    odsSrc(
      "sg.wc", "daten.stadt.sg.ch", "points-of-interest-", "Stadt St.Gallen: Öffentliche WC", CC_BY,
      (r, i) => item("sg.wc", `${i + 1}`, ll(r).lat, ll(r).lon, {
        category: "toilets", name: r.bezeichnun, address: r.adresse, postcode: r.plz, city: r.ort ?? "St.Gallen", canton: "SG",
        opening_hours: r.oeffnungsz, fee: /gebühr|kosten|gratis|fr\./i.test(r.informatio ?? "") ? r.informatio : null,
        phone: r.telefon, props: trim(r),
      }),
      (r) => r.kategorie === "Öffentliche WC",
    ),
    src("zg.stadtmobiliar", "Stadt Zug: Stadtmobiliar", "https://data.zg.ch/store/13/resource/105", TERMS_BY, async (u) => {
      const CAT: Record<string, string> = { "WC-Anlagen": "toilets", "Wasserzapfstellen und Brunnen": "fountain" };
      return (await get<{ features: R[] }>(u)).features.filter((f) => CAT[f.properties.kategorie]).map(({ geometry: g, properties: p }) =>
        item("zg.stadtmobiliar", p.id, g.coordinates[1], g.coordinates[0], {
          category: CAT[p.kategorie], city: "Zug", canton: "ZG", props: trim(p),
          name: `${p.kategorie === "WC-Anlagen" ? "WC-Anlage" : "Wasserzapfstelle/Brunnen"} ${p.invnummer}`,
        }),
      );
    }),
    src("zh.brunnen", "Stadt Zürich: Brunnen", "https://www.ogd.stadt-zuerich.ch/wfs/geoportal/Brunnen", TERMS_OPEN, async () =>
      (await zhWfs("Brunnen", "wvz_brunnen")).filter((f) => f.properties.art !== "privat").map(({ geometry: g, properties: p }) =>
        item("zh.brunnen", p.objectid, g.coordinates[1], g.coordinates[0], {
          category: /Züriwasser|Quellwasser/.test(p.wasserart) ? "drinking_water" : "fountain",
          name: jn(" – ", p.standort, p.ortsbezeichnung) ?? `Brunnen ${p.brunnennummer}`, city: "Zürich", canton: "ZH",
          opening_hours: p.abgestellt === "ja" ? `abgestellt (${p.grund_abstellung ?? "?"})` : null,
          props: trim(Object.fromEntries(Object.entries(p).filter(([k]) => k !== "foto"))),
        }),
      ),
    ),
    odsSrc("sg.brunnen", "daten.stadt.sg.ch", "brunnenkataster", "Stadt St.Gallen: Brunnenkataster", CC_BY, (r) =>
      item("sg.brunnen", r.name.split(",")[0].trim(), ll(r).lat, ll(r).lon, {
        category: r.trinkwasse === "Ja" ? "drinking_water" : "fountain", name: r.name, city: "St.Gallen", canton: "SG", props: trim(r, true),
      }),
    ),
    src("biel.brunnen", "Stadt Biel/Bienne: Brunnen", "https://sig.biel-bienne.ch/datastore/E322_Brunnen-Fontaines/e322_brunnen.json", TERMS_OPEN, async (u) =>
      (await get<{ brunnen: { features: R[] } }>(u)).brunnen.features.map(({ geometry: g, properties: p }) => {
        const [lon, lat] = lv95ToWgs(g.coordinates[0], g.coordinates[1]);
        return item("biel.brunnen", p.ident, lat, lon, {
          category: p.potable === 1 ? "drinking_water" : "fountain", name: p.remarque ?? `Brunnen ${p.ident}`,
          city: "Biel/Bienne", canton: "BE", props: trim({ ...p, lv95: g.coordinates.map((v: number) => +v.toFixed(1)) }),
        });
      }),
    ),
    gpkgSrc(
      "kantonbern.aed", "Kanton Bern: AED (AEDSTO)",
      "https://geofiles.be.ch/geoportal/pub/download/AEDSTO/aedsto.gpkg.zip", "geodb.aedsto_aedsto_vw",
      (rows) => {
      for (const r of rows.slice(0, 500)) if (r.props.lat_deg) lvCheck.push([r.props.lat_deg, r.props.long_deg, +r.lv95[0].toFixed(1), +r.lv95[1].toFixed(1)]);
      return rows.map(({ lat, lon, lv95, props: p }) => item("kantonbern.aed", p.sto_id ?? p.objectid, lat, lon, {
        category: "aed", name: p.titel, address: p.adresse, postcode: p.plz, city: p.ortschaft, canton: "BE",
        opening_hours: jn(": ", p.zugzeit, p.zugang), props: trim({ ...p, telefon: null, lv95: lv95.map((v) => +v.toFixed(1)) }),
      }));
    }),
    odsSrc("bs.aed", "data.bs.ch", "100019", "Kanton Basel-Stadt: Defibrillatoren", CC_BY, (r) =>
      item("bs.aed", r.id, ll(r).lat, ll(r).lon, {
        category: "aed", name: r.standort, address: jn(" ", r.strasse, r.hausnummer),
        postcode: r.plz, city: r.ort, canton: r.kanton ?? "BS", opening_hours: r.verfuegbarkeit, props: trim(r),
      }),
    ),
    sitgSrc("DEAS_144_DEFIBRILLATEURS", "ge.aed", "Canton de Genève: Défibrillateurs (SITG)", (p) => ({
      category: "aed", name: jn(" – ", p.TYPE_DE_LIEU, p.POSITION), address: p.ADRESSE, opening_hours: p.H24 === "OUI" ? "24/7" : p.HORAIRE,
    })),
    sbbSrc("wifistation", "wifi", (r) => r.bpuic, (r) => ({ name: `SBB Wifi@Station ${r.standort}` })),
    sbbSrc("billetautomat", "ticket_machine", (r) => r.id_automat, (r) => ({ name: `Billetautomat ${r.bps_name}` })),
    sbbSrc("haltestelle-wartehallen", "waiting_room", (r) => r.globalid ?? r.sloid, (r) => ({
      name: jn(" ", r.gebaudename, r.bezeichnung_offiziell), address: r.strasse, postcode: r.plz, city: r.ort,
    })),
    odsSrc("bl.apotheken", "data.bl.ch", "10320", "Kanton Basel-Landschaft: Apotheken", TERMS_BY, (r) =>
      item("bl.apotheken", r.gln_betrieb, ll(r).lat, ll(r).lon, {
        category: "pharmacy", name: r.betriebsname, address: jn(" ", r.strasse, r.hausnummer),
        postcode: r.plz, city: r.ort, canton: "BL", props: trim(r),
      }),
    ),
    sitgSrc("GEO_SANTE_VACCINATION_PHARM", "ge.pharmacies", "Canton de Genève: Pharmacies (SITG)", (p) => ({
      category: "pharmacy", name: p.NOM_SITE, address: p.ADRESSE, phone: p.CONTACT?.replace(/^Tel\s*:\s*/i, ""),
    })),
    sitgSrc("GEO_POSTE_PT", "ge.poste", "Canton de Genève: Offices postaux (SITG)", (p) => ({
      category: "post_office", name: p.DESCRIPTION1, postcode: p.NO_POSTAL, city: p.NOM, website: p.LIEN_WWW,
    })),
  ]);

  assert.equal(new Set(items.map((i) => i.id)).size, items.length, "ids unique");
  for (const i of items) {
    const okPaid = i.paid === null || ((i.category === "toilets" || i.category === "shower") && ["free", "paid"].includes(i.paid));
    assert(inBox(i, CH_WIDE) && okPaid, `invalid item ${i.id}`);
  }
  const worst = checkLv95(lvCheck);
  mkdirSync(dirname(OUT), { recursive: true });
  writeFileSync(OUT, JSON.stringify({ generated: new Date().toISOString(), sources, items }));
  const mb = statSync(OUT).size / 1e6;
  assert(mb < 40, `${OUT} is ${mb.toFixed(1)} MB: split per category`);
  console.log(`categories: ${[...groupBy(items, (i) => i.category)].map(([k, v]) => `${k} ${v.length}`).join(", ")}`);
  for (const [s, v] of groupBy(items.filter((i) => i.category === "toilets" || i.category === "shower"), (i) => i.source)) {
    const free = v.filter((i) => i.paid === "free").length, paid = v.filter((i) => i.paid === "paid").length;
    console.log(`paid ${s}: free ${free}, paid ${paid}, unknown ${v.filter((i) => i.paid == null).length}`);
  }
  const okCount = sources.filter((s) => s.fetched_ok).length;
  console.log(
    `wrote ${OUT}: ${items.length} items (${mb.toFixed(2)} MB) from ${okCount}/${sources.length} sources;`
      + ` dropped ${dropped}; LV95 worst ${worst.toFixed(2)} m`,
  );
}
