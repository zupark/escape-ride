"""Self-check for tiler.py on a tiny hand-made map: python3 tools/test_tiler.py"""
import os, sys, tempfile
sys.path.insert(0, os.path.dirname(__file__))
import tiler

OSM = '''<?xml version="1.0" encoding="UTF-8"?>
<osm version="0.6">
 <node id="1" lat="35.95" lon="-79.06" version="1"/>
 <node id="2" lat="35.96" lon="-79.06" version="1"><tag k="barrier" v="bollard"/></node>
 <node id="3" lat="36.02" lon="-79.06" version="1"/>
 <node id="4" lat="35.95" lon="-79.05" version="1"/>
 <way id="10" version="1"><nd ref="1"/><nd ref="2"/><nd ref="3"/>
  <tag k="highway" v="path"/><tag k="surface" v="dirt"/><tag k="name" v="Bolin Creek Trail"/><tag k="lit" v="dropped"/></way>
 <way id="11" version="1"><nd ref="1"/><nd ref="4"/><tag k="highway" v="residential"/><tag k="maxspeed" v="25 mph"/></way>
 <way id="12" version="1"><nd ref="1"/><nd ref="4"/><tag k="building" v="yes"/></way>
</osm>
'''

with tempfile.TemporaryDirectory() as d:
    src = os.path.join(d, 'tiny.osm')
    open(src, 'w').write(OSM)
    m = tiler.build(src, 'test', os.path.join(d, 'out'), version='000000', idx='flex_mem')
    assert m['bbox'] == [35.95, -79.06, 36.02, -79.05], m
    home, north = tiler.tile_key(35.95, -79.06), tiler.tile_key(36.02, -79.06)
    assert home != north and m['tiles'] == 2, m  # way 10 crosses into the next tile row
    t = tiler.read_tile(os.path.join(d, 'out'), m, home)
    ways = {w[0]: w for w in t['w']}
    assert set(ways) == {10, 11}, 'non-highway way 12 must be dropped'
    wid, tags, ids, la, lo, bars = ways[10]
    assert tags == {'highway': 'path', 'surface': 'dirt', 'name': 'Bolin Creek Trail'}, 'only routing tags are kept'
    acc = lambda xs: [sum(xs[:i + 1]) for i in range(len(xs))]
    assert acc(ids) == [1, 2, 3] and acc(la) == [35950000, 35960000, 36020000] and acc(lo) == [-79060000] * 3
    assert bars == [[1, 'bollard']]
    assert [w[0] for w in tiler.read_tile(os.path.join(d, 'out'), m, north)['w']] == [10]
print('tiler self-check passed')
