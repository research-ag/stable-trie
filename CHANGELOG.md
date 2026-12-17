# Stable-trie changelog

## Unreleased

- Bug fix: `Enumeration.size` and `Enumeration.isEmpty`, called on a `Map`, counted the leaves freed by removals too. `Map` and `Enumeration` are the same type, so a module that imports only `Enumeration` calls them when it writes `map.size()`. Both modules now share one `size`. Nothing changes for an `Enumeration`.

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
