// @testmode wasi
//
// `Map` and `Enumeration` are the same type, so code that imports only one
// of the two modules can call its `size` and `isEmpty` on a trie of the
// other, for instance by dot notation. Both must give the same answer, also
// when a `Map` has freed leaves.

import Array "mo:core/Array";
import Blob "mo:core/Blob";
import Nat "mo:core/Nat";

import Enumeration "../src/Enumeration";
import Map "../src/Map";

func k2(i : Nat) : Blob = Array.toBlob([(i / 256).toNat8(), (i % 256).toNat8()]);

let args = {
  pointer_size = 2;
  aridity = 4;
  root_aridity = null;
  key_size = 2;
  value_size = 1;
};

// A map, through additions, removals and the reuse of freed leaves.
do {
  let m = Map.empty(args);
  func check(n : Nat) {
    assert Map.size(m) == n;
    assert Enumeration.size(m) == n;
    assert Map.isEmpty(m) == (n == 0);
    assert Enumeration.isEmpty(m) == (n == 0);
    assert Map.memoryStats(m).used_leaf_count == n;
  };
  check(0);
  for (i in Nat.range(0, 10)) Map.add(m, k2(i), "\00");
  check(10);
  for (i in Nat.range(0, 4)) assert Map.delete(m, k2(i));
  check(6);
  Map.add(m, k2(20), "\00"); // takes a freed leaf
  check(7);
  for (i in Nat.range(4, 10)) assert Map.delete(m, k2(i));
  assert Map.delete(m, k2(20));
  check(0);
  assert Map.memoryStats(m).total_leaf_count == 10;
};

// An enumeration never has freed leaves: `removeLast` retracts the counter.
do {
  let e = Enumeration.empty(args);
  func check(n : Nat) {
    assert Enumeration.size(e) == n;
    assert Map.size(e) == n;
    assert Enumeration.isEmpty(e) == (n == 0);
    assert Enumeration.memoryStats(e).total_leaf_count == n;
  };
  check(0);
  for (i in Nat.range(0, 10)) assert Enumeration.add(e, k2(i), "\00") == i;
  check(10);
  for (_ in Nat.range(0, 4)) assert Enumeration.removeLast(e) != null;
  check(6);
  for (_ in Nat.range(0, 6)) assert Enumeration.removeLast(e) != null;
  check(0);
};
