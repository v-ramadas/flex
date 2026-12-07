#!/usr/bin/env python3
"""Make a weighted GAP graph (.wsg) from an unweighted serialized graph (.sg).

Usage: python3 make_wsg.py in.sg out.wsg [--weight W]

Keeps the topology, vertex IDs and directedness of in.sg and adds weights.
With --weight W every edge gets weight W. Otherwise weights are uniform in
[1,255] (the range GAP's generator uses) and a hash of the edge, so they are
deterministic, symmetric (w(u,v) == w(v,u)) for undirected graphs, and
identical in the out- and in-edge lists of directed graphs.

.sg layout:  bool directed; int64 num_arcs; int64 num_nodes;
             int64 offsets[n+1]; int32 neighs[num_arcs]; (in-edge block if directed)
.wsg is the same with neighs as {int32 v; int32 w}.
"""
import struct
import sys

import numpy as np

CONST_WEIGHT = None   # set by --weight


def edge_weights(u, v, symmetric):
    if CONST_WEIGHT is not None:
        return np.full(len(u), CONST_WEIGHT, dtype=np.int32)
    if symmetric:
        u, v = np.minimum(u, v), np.maximum(u, v)
    x = (u.astype(np.uint64) << np.uint64(32)) | v.astype(np.uint64)
    # splitmix64 finalizer
    x = x + np.uint64(0x9E3779B97F4A7C15)
    x = (x ^ (x >> np.uint64(30))) * np.uint64(0xBF58476D1CE4E5B9)
    x = (x ^ (x >> np.uint64(27))) * np.uint64(0x94D049BB133111EB)
    x = x ^ (x >> np.uint64(31))
    return (x % np.uint64(255) + np.uint64(1)).astype(np.int32)


def read_block(f, n, m):
    off = np.fromfile(f, dtype="<i8", count=n + 1)
    neigh = np.fromfile(f, dtype="<i4", count=m)
    assert len(off) == n + 1 and len(neigh) == m, "truncated .sg"
    return off, neigh


def write_block(f, off, owner, other, w_src, w_dst, symmetric):
    wn = np.empty((len(other), 2), dtype="<i4")
    wn[:, 0] = other
    wn[:, 1] = edge_weights(w_src, w_dst, symmetric)
    off.astype("<i8").tofile(f)
    wn.tofile(f)


def main():
    global CONST_WEIGHT
    args = sys.argv[1:]
    if "--weight" in args:
        i = args.index("--weight")
        CONST_WEIGHT = int(args[i + 1])
        del args[i:i + 2]
    src, dst = args
    with open(src, "rb") as f:
        directed = f.read(1)[0] != 0
        m, n = struct.unpack("<qq", f.read(16))
        out_off, out_neigh = read_block(f, n, m)
        in_off, in_neigh = read_block(f, n, m) if directed else (None, None)
        assert f.read(1) == b"", "trailing bytes: input is not an unweighted .sg"
    with open(dst, "wb") as f:
        f.write(struct.pack("<?qq", directed, m, n))
        u = np.repeat(np.arange(n, dtype=np.int64), np.diff(out_off))
        write_block(f, out_off, u, out_neigh, u, out_neigh.astype(np.int64),
                    not directed)
        if directed:
            v = np.repeat(np.arange(n, dtype=np.int64), np.diff(in_off))
            # in-list of v holds sources u; weight keyed by the arc u->v
            write_block(f, in_off, v, in_neigh, in_neigh.astype(np.int64), v,
                        False)
    w = CONST_WEIGHT if CONST_WEIGHT is not None else "hash[1,255]"
    print(f"{dst}: directed={int(directed)} nodes={n} arcs={m} weight={w}")


if __name__ == "__main__":
    main()
