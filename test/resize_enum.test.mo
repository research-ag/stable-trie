// @testmode wasi
//
// Incremental pointer-size resize for Enumeration.
//
// Enumeration differs from Map for the resize in two ways worth covering:
//
// - leaf_size = key_size + value_size (no Map-style padding).
// - removal goes through `removeLast` → leaf_count decrements directly
//   AND any collapsed internal nodes are pushed onto `empty_nodes_list`.
//   The leaves free list is never populated.

import Blob "mo:core/Blob";
import Nat8 "mo:core/Nat8";
import _Nat64 "mo:core/Nat64"; // dot notation on Nat64
import _Region "mo:core/Region"; // dot notation on `nodes_region`
import Nat_ "mo:core/Nat";

import Array "mo:core/Array";
import Enumeration "../src/Enumeration";

let e = Enumeration.empty({
  pointer_size = 1;
  aridity = 4;
  root_aridity = null;
  key_size = 1;
  value_size = 1;
});

// Add 20 entries (well within ps=1's 128-leaf cap).
for (i in Nat_.range(0, 20)) {
  ignore e.add([i.toNat8()].toBlob(), [i.toNat8()].toBlob());
};

// removeLast a few times to populate empty_nodes_list (Enumeration's only
// free list — leaves are retracted via leaf_count, not pushed).
ignore e.removeLast();
ignore e.removeLast();
ignore e.removeLast();
assert e.size() == 17;
let stats_before = e.memoryStats();

// Grow 1 → 2.
var e_now : Enumeration.Enumeration = e;
do {
  let state = switch (e_now.beginResize(2)) {
    case (?s) s;
    case null { assert false; loop {} };
  };
  while (not Enumeration.stepResize(state, 4)) {};
  e_now := Enumeration.completeResize(state);
};
assert e_now.size() == 17;
for (i in Nat_.range(0, 17)) {
  assert e_now.lookup([i.toNat8()].toBlob()) == ?([i.toNat8()].toBlob(), i);
};
// Node free list survived the migration.
assert e_now.memoryStats().used_node_count == stats_before.used_node_count;

// Shrink 2 → 1.
do {
  let state = switch (e_now.beginResize(1)) {
    case (?s) s;
    case null { assert false; loop {} };
  };
  while (not Enumeration.stepResize(state, 4)) {};
  e_now := Enumeration.completeResize(state);
};
assert e_now.size() == 17;
for (i in Nat_.range(0, 17)) {
  assert e_now.lookup([i.toNat8()].toBlob()) == ?([i.toNat8()].toBlob(), i);
};

// New adds after the round-trip work, and the previously-freed internal
// nodes can be re-used.
ignore e_now.add([(50 : Nat8)].toBlob(), Array.toBlob([0]));
ignore e_now.add([(51 : Nat8)].toBlob(), Array.toBlob([0]));
assert e_now.size() == 19;

// ─── Refusal cases ─────────────────────────────────────────────────────────

func refused(s : ?Enumeration.ResizeState) : Bool = switch s {
  case null true;
  case _ false;
};

// Same-pointer-size: no-op refusal.
assert refused(e_now.beginResize(1));
// Invalid widths.
assert refused(e_now.beginResize(7));
assert refused(e_now.beginResize(0));

// ─── ps=3 for Enumeration: 2 → 3 → 4 → 3 → 2 ───────────────────────────────
//
// Enumeration has no leaf free list (removeLast retracts via leaf_count),
// so the ps=3 cases on the leaves side are trivial. What we cover here is
// the nodes-region rewrite when growing/shrinking through ps=3, plus that
// the surviving empty_nodes_list still resolves after the migration.

do {
  // key+value = 8 so leaf_size doesn't block growth to ps=4 (Enumeration's
  // leaf_size is key_size + value_size, no Map-style padding).
  let e3 = Enumeration.empty({
    pointer_size = 2;
    aridity = 4;
    root_aridity = null;
    key_size = 4;
    value_size = 4;
  });
  func keyOfE(i : Nat) : Blob = Array.toBlob([
    (i % 256).toNat8(),
    ((i / 256) % 256).toNat8(),
    0,
    0,
  ]);
  func valOfE(i : Nat) : Blob = Array.toBlob([
    (i % 256).toNat8(),
    0,
    0,
    0,
  ]);
  for (i in Nat_.range(0, 50)) {
    ignore e3.add(keyOfE(i), valOfE(i));
  };
  // Pop a few so empty_nodes_list is non-empty going into the resize.
  ignore e3.removeLast();
  ignore e3.removeLast();
  let live = 48;
  assert e3.size() == live;

  var en : Enumeration.Enumeration = e3;
  func doResize(target : Nat, batch : Nat) {
    let state = switch (en.beginResize(target)) {
      case (?s) s;
      case null { assert false; loop {} };
    };
    while (not Enumeration.stepResize(state, batch)) {};
    en := Enumeration.completeResize(state);
  };

  doResize(3, 5); // grow 2 → 3
  assert en.size() == live;
  assert en.pointer_size == 3;
  for (i in Nat_.range(0, live)) {
    assert en.lookup(keyOfE(i)) == ?(valOfE(i), i);
  };

  doResize(4, 7); // grow 3 → 4
  assert en.size() == live;
  assert en.pointer_size == 4;

  doResize(3, 4); // shrink 4 → 3
  assert en.size() == live;
  assert en.pointer_size == 3;

  doResize(2, 6); // shrink 3 → 2
  assert en.size() == live;
  assert en.pointer_size == 2;
  for (i in Nat_.range(0, live)) {
    assert en.lookup(keyOfE(i)) == ?(valOfE(i), i);
  };
};

// ─── Shrinking leaves no stale bytes behind ────────────────────────────────
//
// As in resize.test.mo: after a shrink, nodes allocated in the bytes the old
// layout used must start out zero, or they get phantom children, which
// iteration would yield.

do {
  // Keys spread over the whole key space (`i` times an odd constant, a
  // bijection mod 2^32), so new nodes land on all kinds of leftover bytes.
  func keyOf4(i : Nat) : Blob {
    let x = (i * 0x9e37_79b1) % 0x1_0000_0000;
    Array.toBlob([
      (x / 16777216).toNat8(),
      ((x / 65536) % 256).toNat8(),
      ((x / 256) % 256).toNat8(),
      (x % 256).toNat8(),
    ]);
  };
  func valOf4(i : Nat) : Blob = Array.toBlob([(i % 256).toNat8(), 0, 0, (i / 256).toNat8()]);

  // (from, to, batch, keys); 1 key: only the root; 4 keys: one more node.
  for ((from_ps, to_ps, batch, n) in [(4, 2, 7, 600), (8, 2, 1, 600), (3, 2, 13, 600), (4, 2, 1, 1), (8, 3, 1, 4)].values()) {
    var es : Enumeration.Enumeration = Enumeration.empty({
      pointer_size = from_ps;
      aridity = 4;
      root_aridity = null;
      key_size = 4;
      value_size = 4;
    });
    for (i in Nat_.range(0, n)) {
      assert es.add(keyOf4(i), valOf4(i)) == i;
    };
    let old_end = es.root_size +% (es.node_count -% 1) *% es.node_size;

    let state = switch (es.beginResize(to_ps)) {
      case (?s) s;
      case null { assert false; loop {} };
    };
    while (not Enumeration.stepResize(state, batch)) {};
    es := Enumeration.completeResize(state);

    let new_end = es.root_size +% (es.node_count -% 1) *% es.node_size;
    assert new_end < old_end;
    let freed = (old_end -% new_end).toNat();
    assert es.nodes_region.loadBlob(new_end, freed) == Array.repeat<Nat8>(0, freed).toBlob();

    for (i in Nat_.range(n, 2 * n)) {
      assert es.add(keyOf4(i), valOf4(i)) == i;
    };
    assert es.size() == 2 * n;
    var count = 0;
    for ((k, v) in es.entries()) {
      let ?(v2, _) = es.lookup(k) else {
        assert false;
        loop {};
      };
      assert v2 == v;
      count += 1;
    };
    assert count == 2 * n;
    for (i in Nat_.range(0, 2 * n)) {
      assert es.lookup(keyOf4(i)) == ?(valOf4(i), i);
    };
  };
};
