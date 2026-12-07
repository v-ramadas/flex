// Uniform random edge list with an arbitrary vertex count (GAP's -u only takes a power-of-two scale).
// Prints m lines "u v" with u, v drawn independently and uniformly from [0, n), like GAP's uniform generator;
// self loops and duplicates are left for gapbs/converter to drop. Deterministic for a given seed.
// Build: g++ -O3 -std=c++17 -o gen_uniform gen_uniform.cpp
// Usage: ./gen_uniform <n> <m> [seed=27491095] > g.el
#include <cstdio>
#include <cstdlib>
#include <cstdint>
#include <random>

static char buf[1 << 24];
static size_t pos = 0;

static inline void flush_buf() { fwrite(buf, 1, pos, stdout); pos = 0; }

static inline void put_u(uint64_t x) {
  char tmp[24]; int k = 0;
  do { tmp[k++] = char('0' + x % 10); x /= 10; } while (x);
  while (k) buf[pos++] = tmp[--k];
}

int main(int argc, char** argv) {
  if (argc < 3) { fprintf(stderr, "usage: %s n m [seed]\n", argv[0]); return 2; }
  const uint64_t n = strtoull(argv[1], nullptr, 10), m = strtoull(argv[2], nullptr, 10);
  const uint64_t seed = argc > 3 ? strtoull(argv[3], nullptr, 10) : 27491095;
  std::mt19937_64 rng(seed);
  std::uniform_int_distribution<uint64_t> d(0, n - 1);
  for (uint64_t i = 0; i < m; i++) {
    if (pos > sizeof(buf) - 64) flush_buf();
    put_u(d(rng)); buf[pos++] = ' '; put_u(d(rng)); buf[pos++] = '\n';
  }
  flush_buf();
  if (fflush(stdout) != 0 || ferror(stdout)) { perror("write"); return 1; }
  return 0;
}
