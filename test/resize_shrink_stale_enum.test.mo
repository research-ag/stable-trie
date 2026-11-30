// @testmode wasi
//
// Enumeration counterpart of resize_shrink_stale.test.mo: after shrinking
// the pointer size, internal nodes allocated in the old-layout region tail
// must start out all-zero.

import Array "mo:core/Array";
import Iter "mo:core/Iter";
import Nat_ "mo:core/Nat";

import Enumeration "../src/Enumeration";

func keyOf(i : Nat) : Blob = Array.toBlob([
  (i % 256).toNat8(),
  ((i / 256) % 256).toNat8(),
  ((i / 65536) % 256).toNat8(),
  ((i / 16777216) % 256).toNat8(),
]);

func resize(e : Enumeration.Enumeration, new_ps : Nat) : Enumeration.Enumeration {
  let ?state = e.beginResize(new_ps) else { assert false; loop {} };
  while (not Enumeration.stepResize(state, 10)) {};
  Enumeration.completeResize(state);
};

for (new_ps in [3, 2].values()) {
  var e : Enumeration.Enumeration = Enumeration.empty({
    pointer_size = 4;
    aridity = 4;
    root_aridity = ?16;
    key_size = 4;
    value_size = 4;
  });

  let N = 200;
  for (i in Nat_.range(0, N)) assert e.add(keyOf(i), keyOf(i)) == i;

  e := resize(e, new_ps);

  let M = 600;
  for (i in Nat_.range(N, M)) assert e.add(keyOf(i), keyOf(i)) == i;

  assert e.size() == M;
  for (i in Nat_.range(0, M)) assert e.lookup(keyOf(i)) == ?(keyOf(i), i);
  assert e.keys().toArray().size() == M;

  // removeLast all the way down must leave a consistent, empty trie.
  e.truncate(0);
  assert e.size() == 0;
  assert e.keys().next() == null;
};
