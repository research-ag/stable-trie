// @testmode wasi
//
// Enumeration counterpart of the aridity-2 part of `long_key.test.mo`:
// `removeLast` recurses once per trie level, and must work on the deepest
// chain the constructor allows (aridity 2, 2048-byte keys, 16,383 levels).

import Array "mo:core/Array";
import Enumeration "../src/Enumeration";

let key_size = 2048;
func key(last : Nat8) : Blob = Array.tabulate<Nat8>(key_size, func i = if (i + 1 == key_size) last else 0).toBlob();

let e = Enumeration.empty({
  pointer_size = 4;
  aridity = 2;
  root_aridity = null;
  key_size;
  value_size = 0;
});
assert e.add(key(0), "") == 0;
assert e.add(key(1), "") == 1;
assert e.memoryStats().used_node_count == 8 * key_size; // root + 8 * key_size - 1 chain nodes
assert e.removeLast() == ?(key(1), "");
assert e.size() == 1 and e.memoryStats().used_node_count == 1;
assert e.lookup(key(0)) == ?("", 0);
