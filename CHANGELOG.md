# Stable-trie changelog

## 0.2.2

- Add access by leaf index to `Map`: `insertLeaf` and `insertLeafChecked` (like `insert`, plus the index), `lookupLeaf` (like `get`, plus the index), `keyAt`, `valueAt` and `setValueAt`. An entry keeps its index while it lives, including across a pointer-size resize; freed indexes are reused last-in-first-out. See the README.
- `Map`'s free list of removed leaves keeps its links in `min(pointer_size, key_size)` bytes, inside the key bytes of the freed leaves (was `pointer_size` bytes, which reached into the value when `key_size < pointer_size`). So a `setValueAt` through the stale index of a removed entry can spoil values but never the map's structure. Maps from earlier versions are read as is, since the two encodings agree byte for byte, and switch to the narrow links at their next pointer-size resize. The width is stored in the free list, so inserts and removals cost the same as before.
- No change to the stored state: a `Map` or `Enumeration` from an earlier version is used as is.
- Fix the `Map.beginResize` doc comment: freed leaves on the free list do not prevent a resize.

## 0.2.1

- **Breaking:** `empty` now limits the key size by aridity: at most 2048 bytes at aridity 2, 4096 bytes at aridity 4 and 8192 bytes otherwise (slightly more with a larger root aridity). Removal recurses once per trie level, and keys that share a long prefix built chains deep enough to exhaust the canister's call stack, so such keys could not be removed. Existing tries are not affected.
- Bug fix: keys longer than 8192 bytes broke the trie: inserting two keys that differ only after byte 8192 trapped. `empty` now rejects them.
- Bug fix: shrinking the pointer size (`beginResize` / `stepResize` / `completeResize` to a smaller `pointer_size`) left the old layout's bytes past the new end of the nodes region in place. Nodes allocated after the resize were placed there and started with leftover child pointers, so iteration could yield phantom entries and inserts could trap. Lookups of the keys present were not affected. `stepResize` now zeroes those bytes as it goes. A `Map` or `Enumeration` already shrunk by an earlier version keeps them: nodes it has allocated there since may hold phantom children, which only a rebuild removes, and nodes it allocates later still start on leftover bytes.
- Bump `core` dependency from `2.6.2` to `2.7.2`.
- Updated documentation.

## 0.2.0

- Add new metrics to `toValue()`: `stable_trie_constant{constant="aridity"}` and `{constant="root_aridity"}`.
- **Breaking:** Rename the `MemoryStats` field `byte_size` to `total_bytes`.
- **Breaking:** Rename metrics in `toValue()`: `stable_trie_pointer_size`, `stable_trie_value_size` and `stable_trie_key_size` become `stable_trie_constant` with a `constant` label (`pointer_size`, `value_size`, `key_size`); `stable_trie_byte_size` becomes `stable_trie_total_bytes`.
- Bug fix: prevent out-of-bound Region access in a rare edge case.
- Updated documentation.
- Bump `core` dependency from `2.5.0` to `2.6.2`.
- Compile warning-free with moc 2.0.0 (dot notation, `.values()`); example migrated to moc 2.0.0.
- Benchmarks: +5% (`Enumeration`) and +8% (`Map`) instructions due to the compiler switch to the 64-bit heap; the benchmark files were renamed.

## 0.1.3

- Add support for `pointer_size = 3`
- Add `nodes_region_pages` and `leaves_region_pages` fields to `MemoryStats`
- Expose those plus `pointer_size` / `key_size` / `value_size` as Prometheus metrics in `toValue`

## 0.1.2

- In-place ability to change the pointer-size (see README)
- **Breaking**: Internal representation is not compatible with 0.1.1

## 0.1.1

- Add promtracker integration with `toValue` function
- Unify `memoryStats()` output across Enumeration and Map
- Add `example/` directory

## 0.1.0

- Rewrite of `Map` and `Enumeration` as static records, not classes, that can be declared stable.
- Re-design `Map` API to align with conventions from core/Map
- Re-design `Enumeration` API to align with conventions from core/List
- New functions `removeLast(), truncate()` to delete highest-index elements in `Enumeration`
- Bugfix in `Enumeration.slice` (left boundary was ignored)

## 0.0.8

- Bump core dependency to 2.5.0
- Fix README errors

## 0.0.7

- Use bench-helper package
- Bump core dependency

## 0.0.6

- Bump core dependency
- Simplify bench code (needs mops >= 2.1.0)

## 0.0.5

- Fix potential underflow trap in memoryStats
- Improve benchmark accuracy
- Add documentation
- Update dependencies
- Organize code into internal/ directory

## 0.0.4

- Optimise instructions and heap usage

## 0.0.3

- Switch from base to core 2.0.0

## 0.0.2

- Improve performance
- Leverage Blob random index from moc 0.14.8

## 0.0.1

- Initial version
