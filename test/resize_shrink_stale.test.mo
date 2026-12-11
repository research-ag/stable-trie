// @testmode wasi
//
// Regression test: after shrinking the pointer size, the tail of the nodes
// region (between the new and the old end of the node array) still holds
// old-layout bytes. Fresh internal nodes allocated there must not inherit
// those bytes as child pointers.

import Array "mo:core/Array";
import Iter "mo:core/Iter";
import Nat_ "mo:core/Nat";

import Map "../src/Map";

func keyOf(i : Nat) : Blob = Array.toBlob([
  (i % 256).toNat8(),
  ((i / 256) % 256).toNat8(),
  ((i / 65536) % 256).toNat8(),
  ((i / 16777216) % 256).toNat8(),
]);

func resize(m : Map.Map, new_ps : Nat) : Map.Map {
  let ?state = m.beginResize(new_ps) else { assert false; loop {} };
  while (not Map.stepResize(state, 10)) {};
  Map.completeResize(state);
};

var m : Map.Map = Map.empty({
  pointer_size = 4;
  aridity = 4;
  root_aridity = null;
  key_size = 4;
  value_size = 4;
});

let N = 200;
for (i in Nat_.range(0, N)) m.add(keyOf(i), keyOf(i));

m := resize(m, 2);

// Add many new keys after the shrink: their internal nodes are allocated in
// the region tail that used to hold old-layout nodes.
let M = 600;
for (i in Nat_.range(N, M)) m.add(keyOf(i), keyOf(i));

assert m.size() == M;
for (i in Nat_.range(0, M)) assert m.get(keyOf(i)) == ?keyOf(i);
assert m.entries().toArray().size() == M;
assert m.keys().toArray().size() == M;
