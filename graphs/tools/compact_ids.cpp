// Order-preserving vertex-id compaction of a text edge list: every id that appears is replaced by its rank among the
// distinct ids (smallest id -> 0), so isolated id gaps disappear but the relative vertex order is kept.
// Reads the input twice through `<cmd> <file>` (e.g. zcat for .gz); skips lines starting with # or %.
// Prints "u v" lines to stdout and the id count / max id to stderr.
// Build: g++ -O3 -std=c++17 -o compact_ids compact_ids.cpp
// Usage: ./compact_ids <decompress-cmd> <file> > out.el      e.g. ./compact_ids zcat com-friendster.ungraph.txt.gz
#include <cstdio>
#include <cstdlib>
#include <cstdint>
#include <string>
#include <vector>

static FILE* open_in(const char* cmd, const char* file) {
  std::string c = std::string(cmd) + " '" + file + "'";
  FILE* p = popen(c.c_str(), "r");
  if (!p) { perror("popen"); exit(1); }
  return p;
}

// Calls f(u, v) for each edge line.
template <typename F>
static void scan(FILE* in, F f) {
  static char line[1 << 16];
  while (fgets(line, sizeof(line), in)) {
    if (line[0] == '#' || line[0] == '%') continue;
    char* e;
    uint64_t u = strtoull(line, &e, 10);
    if (e == line) continue;
    char* e2;
    uint64_t v = strtoull(e, &e2, 10);
    if (e2 == e) continue;
    f(u, v);
  }
}

static char obuf[1 << 24];
static size_t opos = 0;
static inline void put_u(uint64_t x) {
  char t[24]; int k = 0;
  do { t[k++] = char('0' + x % 10); x /= 10; } while (x);
  while (k) obuf[opos++] = t[--k];
}

int main(int argc, char** argv) {
  if (argc != 3) { fprintf(stderr, "usage: %s <decompress-cmd> <file>\n", argv[0]); return 2; }
  std::vector<uint8_t> seen;
  uint64_t edges = 0;
  FILE* in = open_in(argv[1], argv[2]);
  scan(in, [&](uint64_t u, uint64_t v) {
    uint64_t mx = u > v ? u : v;
    if (mx >= seen.size()) seen.resize(mx + 1 + (mx >> 3), 0);
    seen[u] = seen[v] = 1;
    edges++;
  });
  if (pclose(in) != 0) { fprintf(stderr, "pass 1: input command failed\n"); return 1; }

  std::vector<uint32_t> rank(seen.size());
  uint64_t n = 0, maxid = 0;
  for (uint64_t i = 0; i < seen.size(); i++) {
    rank[i] = (uint32_t)n;
    if (seen[i]) { n++; maxid = i; }
  }
  if (n > UINT32_MAX) { fprintf(stderr, "too many ids\n"); return 1; }
  fprintf(stderr, "compact_ids: %llu edges, %llu distinct ids, max id %llu\n",
          (unsigned long long)edges, (unsigned long long)n, (unsigned long long)maxid);
  std::vector<uint8_t>().swap(seen);

  uint64_t edges2 = 0;
  in = open_in(argv[1], argv[2]);
  scan(in, [&](uint64_t u, uint64_t v) {
    if (opos > sizeof(obuf) - 64) { fwrite(obuf, 1, opos, stdout); opos = 0; }
    put_u(rank[u]); obuf[opos++] = ' '; put_u(rank[v]); obuf[opos++] = '\n';
    edges2++;
  });
  if (pclose(in) != 0) { fprintf(stderr, "pass 2: input command failed\n"); return 1; }
  fwrite(obuf, 1, opos, stdout);
  if (fflush(stdout) != 0 || ferror(stdout)) { perror("write"); return 1; }
  if (edges2 != edges) { fprintf(stderr, "pass 2 read %llu edges, pass 1 %llu\n", (unsigned long long)edges2, (unsigned long long)edges); return 1; }
  return 0;
}
