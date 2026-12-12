// @testmode wasi
//
// `LinkedList` links of every width 1 .. 7: a link uses every byte of its
// width and no byte beyond it. The trie's leaf list uses widths that are
// not pointer sizes (`min(pointer_size, key_size)`, e.g. 7). The trie
// stores only leaf indexes below `256 ** key_size` in these links, so
// through a `Map` the top bytes of wide links are always zero; this test
// reaches them directly.

import Nat_ "mo:core/Nat";
import Region "mo:core/Region";

import LinkedList "../src/internal/linked-list";

let region = Region.new();
assert region.grow(1) != 0xffff_ffff_ffff_ffff;

for (width in Nat_.range(1, 8)) {
  let bits = (8 * width).toNat64();
  // A link with the lowest and the highest bit of its width set.
  let link : Nat64 = (1 << (bits - 1)) | 1;
  let fill : Nat64 = 0xaaaa_aaaa_aaaa_aaaa;

  // Items of 8 bytes; item 3's slot is at byte 24, item 5's at byte 40.
  region.storeNat64(24, fill);
  region.storeNat64(40, fill);
  let list = LinkedList.empty(0, 8, width.toNat64());
  let mask = list.loadMask;
  assert mask == (1 << bits) - 1;

  // The bottom item has no link, so nothing is written at its slot (which
  // lies far outside the region).
  list.push(region, link);
  list.push(region, 3); // writes `link` into item 3's slot
  list.push(region, 5); // writes 3 into item 5's slot
  assert region.loadNat64(24) & mask == link;
  assert region.loadNat64(24) & ^mask == fill & ^mask; // beyond the width: untouched
  assert region.loadNat64(40) & mask == 3;

  assert list.pop(region) == ?5;
  assert list.pop(region) == ?3;
  assert list.last_empty_item == link; // all `width` bytes read back
  assert list.count == 1;
  // Popping clears the link, and only the link.
  assert region.loadNat64(24) == fill & ^mask;
  assert region.loadNat64(40) == fill & ^mask;
};
