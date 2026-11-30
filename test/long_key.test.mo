// @testmode wasi
//
// Regression test: bit positions inside a key are tracked as `Nat16`, so
// `key_size * 8` must fit in a `Nat16`. Before `empty` enforced this, a
// key_size of e.g. 8200 was accepted, and two keys sharing a prefix longer
// than 8192 bytes made the position counter wrap around: `putOrTrap` then
// compared the leading bytes again forever and allocated internal nodes
// until it trapped with "pointer size overflow".
//
// The largest allowed key_size (8191) must work even for keys that only
// differ in their very last bit.

import Array "mo:core/Array";
import Iter "mo:core/Iter";
import Map "../src/Map";

let key_size = 8191;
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
