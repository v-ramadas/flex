// Copyright (c) 2015, The Regents of the University of California (Regents)
// See LICENSE.txt for license details

#include <algorithm>
#include <iostream>
#include <vector>

#include "benchmark.h"
#include "sim_api.h"
#include "builder.h"
#include "command_line.h"
#include "graph.h"
#include "pvector.h"
#ifdef POPT_HOOKS
#include "popt_hooks.h"   // CacheSim inc/popt_hooks.h (build with -I../CacheSim/inc)
#endif


// OpenMP variant of pr_spmv.cc (only change: schedule(static) in the main loop). Build: make pr_spmv_omp PAR_FLAG=-fopenmp
//
// -DPOPT_HOOKS builds pr_spmv_omp_popt (flex build.sh): the pull loop as the HPCA'21 P-OPT code's annotated pr.cc
// (POPT-CacheSim-HPCA21/applications/popt/pr.cc) - 256 epochs of destinations, one parallel for per epoch
// (schedule(dynamic, 64)), so all threads stay in one epoch - and its hooks sent to CacheSim with Sniper SimUser
// magic (inc/popt_hooks.h): the irregular array (outgoing_contrib), the in-neighbour CSR, the P-OPT window and the
// destination being processed. Without -DPOPT_HOOKS this file compiles to the unchanged pr_spmv_omp.
/*
GAP Benchmark Suite
Kernel: PageRank (PR)
Author: Scott Beamer

Will return pagerank scores for all vertices once total change < epsilon

This legacy PR implementation uses the traditional iterative approach. This is
done to ease comparisons to other implementations (often use same algorithm),
but it is not necessarily the fastest way to implement it. It performs each
iteration as a sparse-matrix vector multiply (SpMV), and values are not visible
until the next iteration (like Jacobi-style method).
*/


using namespace std;

typedef float ScoreT;
const float kDamp = 0.85;

pvector<ScoreT> PageRankPull(const Graph &g, int max_iters, double epsilon = 0,
                             bool logging_enabled = false) {
  const ScoreT init_score = 1.0f / g.num_nodes();
  const ScoreT base_score = (1.0f - kDamp) / g.num_nodes();
  pvector<ScoreT> scores(g.num_nodes(), init_score);
  pvector<ScoreT> outgoing_contrib(g.num_nodes());
  for (int iter=0; iter < max_iters; iter++) {
    double error = 0;
    #pragma omp parallel for
    for (NodeID n=0; n < g.num_nodes(); n++)
      outgoing_contrib[n] = scores[n] / g.out_degree(n);
    std::fflush(stdout);
    SimRoiStart();                 // Sniper magic: ROI start (sim_api.h)
#ifndef POPT_HOOKS
    #pragma omp parallel for reduction(+ : error) schedule(static)
    for (NodeID u=0; u < g.num_nodes(); u++) {
      ScoreT incoming_total = 0;
      for (NodeID v : g.in_neigh(u))
        incoming_total += outgoing_contrib[v];
      ScoreT old_score = scores[u];
      scores[u] = base_score + kDamp * incoming_total;
      error += fabs(scores[u] - old_score);
    }
#else
    // HPCA'21: PIN_RegisterDataType(outgoing_contrib, IRREGDATA, ...), PIN_UpdateIrregRanges(0, n)
    SimUser(POPT_HOOK_ARRAY_BASE, reinterpret_cast<unsigned long>(outgoing_contrib.data()));
    SimUser(POPT_HOOK_ARRAY_BYTES, (unsigned long)g.num_nodes() * sizeof(ScoreT));
    SimUser(POPT_HOOK_ELEM_SIZE, sizeof(ScoreT));
    SimUser(POPT_HOOK_CSR, 1);     // in-neighbours
    SimUser(POPT_HOOK_WINDOW, 1);
    const NodeID num_epochs = 256;
    const NodeID epoch_size = (g.num_nodes() + num_epochs - 1) / num_epochs;
    for (NodeID e = 0; e < num_epochs; e++) {
      const NodeID start = e * epoch_size;
      const NodeID end = e == num_epochs - 1 ? g.num_nodes() : std::min<NodeID>(g.num_nodes(), (e + 1) * epoch_size);
      #pragma omp parallel for reduction(+ : error) schedule(dynamic, 64)
      for (NodeID u = start; u < end; u++) {
        SimUser(POPT_HOOK_INDEX, (unsigned long)u);   // HPCA'21: PIN_UpdateRegIndex(u, tid)
        ScoreT incoming_total = 0;
        for (NodeID v : g.in_neigh(u))
          incoming_total += outgoing_contrib[v];
        ScoreT old_score = scores[u];
        scores[u] = base_score + kDamp * incoming_total;
        error += fabs(scores[u] - old_score);
      }
    }
    SimUser(POPT_HOOK_WINDOW, 0);  // HPCA'21: PIN_UpdateIrregRanges(-1, -1)
#endif
    SimRoiEnd();                   // Sniper magic: ROI end
    std::fflush(stdout);
    if (logging_enabled)
      PrintStep(iter, error);
    if (error < epsilon)
      break;
  }
  return scores;
}


void PrintTopScores(const Graph &g, const pvector<ScoreT> &scores) {
  vector<pair<NodeID, ScoreT>> score_pairs(g.num_nodes());
  for (NodeID n=0; n < g.num_nodes(); n++) {
    score_pairs[n] = make_pair(n, scores[n]);
  }
  int k = 5;
  vector<pair<ScoreT, NodeID>> top_k = TopK(score_pairs, k);
  for (auto kvp : top_k)
    cout << kvp.second << ":" << kvp.first << endl;
}


// Verifies by asserting a single serial iteration in push direction has
//   error < target_error
bool PRVerifier(const Graph &g, const pvector<ScoreT> &scores,
                        double target_error) {
  const ScoreT base_score = (1.0f - kDamp) / g.num_nodes();
  pvector<ScoreT> incoming_sums(g.num_nodes(), 0);
  double error = 0;
  for (NodeID u : g.vertices()) {
    ScoreT outgoing_contrib = scores[u] / g.out_degree(u);
    for (NodeID v : g.out_neigh(u))
      incoming_sums[v] += outgoing_contrib;
  }
  for (NodeID n : g.vertices()) {
    error += fabs(base_score + kDamp * incoming_sums[n] - scores[n]);
    incoming_sums[n] = 0;
  }
  PrintTime("Total Error", error);
  return error < target_error;
}


int main(int argc, char* argv[]) {
  CLPageRank cli(argc, argv, "pagerank", 1e-4, 20);
  if (!cli.ParseArgs())
    return -1;
  Builder b(cli);
  Graph g = b.MakeGraph();
  auto PRBound = [&cli] (const Graph &g) {
    return PageRankPull(g, cli.max_iters(), cli.tolerance(), cli.logging_en());
  };
  auto VerifierBound = [&cli] (const Graph &g, const pvector<ScoreT> &scores) {
    return PRVerifier(g, scores, cli.tolerance());
  };
  BenchmarkKernel(cli, g, PRBound, PrintTopScores, VerifierBound);
  return 0;
}
