// @testmode wasi
//
// Regression test: bit positions inside a key are tracked as `Nat16`, so
// `key_size * 8` must fit in a `Nat16`. Before `empty` enforced this, a
// key_size of e.g. 8200 was accepted, and two keys sharing a prefix longer
// than 8192 bytes made the position counter wrap around: `putOrTrap` then
// compared the leading bytes again forever and allocated internal nodes
// until it trapped with "pointer size overflow".
//
// The largest allowed key_size (8192, i.e. exactly 2 ** 16 bits) must work
// even for keys that only differ in their very last bit.

import Array "mo:core/Array";
import Iter "mo:core/Iter";
import Map "../src/Map";

let key_size = 8192;
let m = Map.empty({
  pointer_size = 2;
  aridity = 256;
  root_aridity = null;
  key_size;
  value_size = 1;
});
func key(last : Nat8) : Blob = Array.tabulate<Nat8>(key_size, func i = if (i + 1 == key_size) last else 0).toBlob();

m.add(key(1), "\01");
m.add(key(2), "\02");
m.add(key(3), "\03");
assert m.size() == 3;
assert m.get(key(1)) == ?"\01";
assert m.get(key(2)) == ?"\02";
assert m.get(key(3)) == ?"\03";
assert m.get(key(4)) == null;
assert m.keys().toArray() == [key(1), key(2), key(3)];

assert m.take(key(2)) == ?"\02";
assert m.delete(key(1));
assert m.size() == 1;
assert m.get(key(3)) == ?"\03";
// The whole chain collapsed back into a single leaf below the root.
assert m.memoryStats().used_node_count == 1;

// Aridity 2 consumes one bit per level, so its keys are limited to 2048
// bytes: the trie may be at most 2 ** 14 levels deep, because removal
// recurses once per level. Keys that differ only in their last bit build
// the deepest possible chain (16,383 levels), and removing one of them
// must not exhaust the stack.
let key_size2 = 2048;
func key2(last : Nat8) : Blob = Array.tabulate<Nat8>(key_size2, func i = if (i + 1 == key_size2) last else 0).toBlob();
let args2 = {
  pointer_size = 4;
  aridity = 2;
  root_aridity = null;
  key_size = key_size2;
  value_size = 0;
};

let m2 = Map.empty(args2);
m2.add(key2(0), "");
m2.add(key2(1), "");
m2.add(key2(0x80), "");
assert m2.size() == 3;
assert m2.containsKey(key2(1));
assert not m2.containsKey(key2(2));
assert m2.keys().toArray() == [key2(0), key2(1), key2(0x80)];
assert m2.memoryStats().used_node_count == 8 * key_size2; // root + 8 * key_size2 - 1 chain nodes
assert m2.delete(key2(1));
assert m2.delete(key2(0x80));
assert m2.size() == 1 and m2.memoryStats().used_node_count == 1;
