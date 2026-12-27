#!/usr/bin/env python3
"""slow-net.py <root of a checkout>: lets a debug build take a port for all of the map's and the world's requests (`-santiago.net.port 8479`, see slow.py).
To measure with only, never to be committed. Without the argument the app is as it was. Twice does nothing more."""
import os, sys

A, B = "ios/Santiago/World/Model/TileFeed.swift", "ios/Santiago/Map/MapCanvas.swift"
proxy = '["HTTPSEnable": 1, "HTTPSProxy": "127.0.0.1", "HTTPSPort": slowPort]'
port = 'let slowPort = UserDefaults.standard.integer(forKey: "santiago.net.port")'
after = {
    A: ('        c.httpAdditionalHeaders = ["User-Agent": "MapClient/1.0"]\n',
        f'        #if DEBUG\n        {port}\n        if slowPort > 0 {{ c.connectionProxyDictionary = {proxy} }}\n        #endif\n'),
    B: ('            MLNNetworkConfiguration.sharedManager.sessionConfiguration = none\n        }\n',
        f'        {port}\n        if slowPort > 0 {{\n            let slow: URLSessionConfiguration = MLNNetworkConfiguration.sharedManager.sessionConfiguration\n'
        f'            slow.connectionProxyDictionary = {proxy}\n            MLNNetworkConfiguration.sharedManager.sessionConfiguration = slow\n        }}\n'),
}
for f, (line, more) in after.items():
    p = os.path.join(sys.argv[1], f); s = open(p).read()
    if more in s: print("there already:", f); continue
    if s.count(line) != 1: sys.exit(f"{f}: its place is there {s.count(line)} times")
    open(p, "w").write(s.replace(line, line + more)); print("put in:", f)
