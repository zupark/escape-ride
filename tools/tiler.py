"""Cut an OpenStreetMap extract (already filtered to highways) into gzipped 0.1-degree tiles, packed into
one or more big files plus a small JSON description. The app range-downloads just the tiles it needs.

    python3 tiler.py highways.osm.pbf us-south out/

Writes out/<region>-<version>.<part>.bin and out/<region>.json:
  {"region", "version", "bbox": [minLat, minLon, maxLat, maxLon], "indexLength", "parts": [file, ...]}
Part 0 starts with the gzipped JSON index {"<tile>": [part, offset, length]} (offsets after the index in part 0).

Tile = gzipped JSON {"w": [[wayId, tags, nodeIdDeltas, latDeltas, lonDeltas, [[nodeIndex, barrier], ...]], ...]},
coordinates as integer micro-degrees, deltas from the previous node of the same way (first one absolute).
"""
import gzip, json, math, os, subprocess, sys, tempfile, time
import osmium

KEEP = {'highway', 'access', 'bicycle', 'surface', 'mtb:scale', 'incline', 'sac_scale', 'maxspeed', 'area',
        # ride planning: street names for directions, one-ways, bike lanes
        'name', 'oneway', 'oneway:bicycle', 'junction', 'cycleway', 'cycleway:both', 'cycleway:left', 'cycleway:right'}
BARRIERS = {'bollard', 'block', 'cycle_barrier', 'jersey_barrier', 'kissing_gate', 'stile', 'turnstile', 'fence', 'wall'}
DEG = 0.1
PART_MAX = 1_800_000_000  # GitHub release assets must stay under 2 GiB


def tile_key(lat, lon):
    return f'{math.floor(lat / DEG)}_{math.floor(lon / DEG)}'


class Ways(osmium.SimpleHandler):
    def __init__(self, out):
        super().__init__()
        self.out, self.barrier = out, {}
        self.bbox = [90.0, 180.0, -90.0, -180.0]

    def node(self, n):  # nodes come before ways in a sorted extract
        b = n.tags.get('barrier')
        if b in BARRIERS:
            self.barrier[n.id] = b

    def way(self, w):
        tags = {k: v for k, v in w.tags if k in KEEP}
        if 'highway' not in tags:
            return
        ids, la, lo = [], [], []
        for nd in w.nodes:
            if not nd.location.valid():
                continue  # node cut off at the extract's edge
            ids.append(nd.ref); la.append(round(nd.location.lat * 1e6)); lo.append(round(nd.location.lon * 1e6))
        if len(ids) < 2:
            return
        d = lambda xs: [xs[0]] + [b - a for a, b in zip(xs, xs[1:])]
        bars = [[i, self.barrier[r]] for i, r in enumerate(ids) if r in self.barrier]
        rec = json.dumps([w.id, tags, d(ids), d(la), d(lo), bars], separators=(',', ':'))
        bb = self.bbox
        bb[0], bb[1] = min(bb[0], min(la) / 1e6), min(bb[1], min(lo) / 1e6)
        bb[2], bb[3] = max(bb[2], max(la) / 1e6), max(bb[3], max(lo) / 1e6)
        for k in {tile_key(a / 1e6, b / 1e6) for a, b in zip(la, lo)}:
            self.out.write(f'{k}\t{rec}\n')


def build(pbf, region, out_dir, version=None, idx='sparse_mem_array'):
    os.makedirs(out_dir, exist_ok=True)
    version = version or time.strftime('%y%m%d')
    tmp = tempfile.mkdtemp(dir=out_dir)
    lines, sorted_lines = os.path.join(tmp, 'lines.txt'), os.path.join(tmp, 'sorted.txt')
    with open(lines, 'w') as f:
        h = Ways(f)
        h.apply_file(pbf, locations=True, idx=idx)
    # External sort groups each tile's ways together without holding the region in memory.
    subprocess.run(['sort', '-t', '\t', '-k1,1', '-S', '40%', '-T', tmp, '-o', sorted_lines, lines],
                   check=True, env={**os.environ, 'LC_ALL': 'C'})
    os.remove(lines)

    index, parts, blobs = {}, [], []  # blobs: per part, list of (tile, bytes) waiting to be written
    part_path = lambda i: os.path.join(out_dir, f'{region}-{version}.{i}.bin')
    cur, cur_size, data_files = 0, 0, []

    def flush(tile, recs):
        nonlocal cur, cur_size, f_data
        blob = gzip.compress(('{"w":[' + ','.join(recs) + ']}').encode(), 6)
        if cur_size + len(blob) > PART_MAX and cur_size > 0:
            f_data.close(); cur += 1; cur_size = 0
            f_data = open(os.path.join(tmp, f'data{cur}'), 'wb'); data_files.append(f_data.name)
        index[tile] = [cur, cur_size, len(blob)]
        f_data.write(blob); cur_size += len(blob)

    f_data = open(os.path.join(tmp, 'data0'), 'wb'); data_files.append(f_data.name)
    tile, recs, seen = None, [], set()
    with open(sorted_lines) as f:
        for line in f:
            k, rec = line.rstrip('\n').split('\t', 1)
            if k != tile:
                if tile is not None:
                    flush(tile, recs)
                tile, recs, seen = k, [], set()
            if rec not in seen:
                seen.add(rec); recs.append(rec)
    if tile is not None:
        flush(tile, recs)
    f_data.close()
    os.remove(sorted_lines)

    idx_blob = gzip.compress(json.dumps(index, separators=(',', ':')).encode(), 9)
    for i, data in enumerate(data_files):
        with open(part_path(i), 'wb') as out:
            if i == 0:
                out.write(idx_blob)
            with open(data, 'rb') as src:
                while chunk := src.read(1 << 24):
                    out.write(chunk)
        os.remove(data)
        parts.append(os.path.basename(part_path(i)))
    os.rmdir(tmp)
    meta = {'region': region, 'version': version, 'bbox': [round(x, 4) for x in h.bbox], 'indexLength': len(idx_blob),
            'parts': parts, 'tiles': len(index)}
    with open(os.path.join(out_dir, f'{region}.json'), 'w') as f:
        json.dump(meta, f)
    return meta


def read_tile(out_dir, meta, tile):
    """Read one tile back the way the app does (used by the self-check)."""
    part, off, n = json.loads(gzip.decompress(open(os.path.join(out_dir, meta['parts'][0]), 'rb').read(meta['indexLength'])))[tile]
    with open(os.path.join(out_dir, meta['parts'][part]), 'rb') as f:
        f.seek(off + (meta['indexLength'] if part == 0 else 0))
        return json.loads(gzip.decompress(f.read(n)))


if __name__ == '__main__':
    pbf, region, out = sys.argv[1:4]
    t = time.time()
    m = build(pbf, region, out, version=os.environ.get('TILES_VERSION'))
    print(json.dumps(m), f'{time.time() - t:.0f}s')
