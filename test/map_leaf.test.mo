// @testmode wasi
//
// The leaf-index API of Map (`insertLeaf`, `insertLeafChecked`,
// `lookupLeaf`, `keyAt`, `valueAt`, `setValueAt`) and the lifetime of a
// leaf index, which callers that store indexes rely on:
//
//   A. the API itself;
//   B. an index stays the same while its entry lives: across overwrites,
//      across inserts and deletes of other keys, and across the trie splits
//      and collapses those cause;
//   C. a removal zeroes the leaf, and freed indexes are reused
//      last-in-first-out by every insertion path, before any fresh index;
//   D. indexes survive a pointer-size resize (`beginResize` to
//      `completeResize`) with keys and values intact, and the free list
//      keeps its order;
//   E. a `setValueAt` through the stale index of a removed entry cannot
//      damage the map, even when key_size < pointer_size;
//   F. a map from 0.2.1 or earlier, whose free-list links are `pointer_size` bytes
//      wide, reads as is and moves to the narrow links at its next resize;
//   G. all of this holds for every pointer-size resize: each ordered pair
//      of pointer sizes, there and back, for a range of key and value sizes.
//
// The traps on out-of-range indexes are covered by map_leaf_trap.test.mo.

import Array "mo:core/Array";
import Blob "mo:core/Blob";
import List "mo:core/List";
import Nat_ "mo:core/Nat";
import Nat64_ "mo:core/Nat64";
import VarArray "mo:core/VarArray";
import Seiran128 "mo:prng/Seiran128";

import Map "../src/Map";
import LinkedList "../src/internal/linked-list";

// ─── Helpers ────────────────────────────────────────────────────────────────

// Key number `i` of byte length `size >= 2`. Keys come in pairs (2j, 2j+1)
// that share all but the lowest bit, so inserting both builds a chain of
// internal nodes down to the last key bit, and deleting one collapses that
// chain and moves the other's leaf pointer up to the top. The first
// `size - 1` bytes are `j` times an odd constant mod 2^(8 (size - 1)), a
// bijection, so keys are distinct for `j < 2^(8 (size - 1))` and spread
// over the root. A 1-byte key is just `i`, for `i < 256`.
func keyOf(size : Nat, i : Nat) : Blob {
  if (size == 1) return [(i % 256).toNat8()].toBlob();
  let bits = 8 * (size - 1 : Nat);
  let h = ((i / 2) * 0x9E37_79B1) % (2 ** bits);
  Array.tabulate<Nat8>(
    size,
    func(b) = if (b + 1 == size) (i % 2).toNat8() else ((h / 2 ** (bits - 8 * (b + 1) : Nat)) % 256).toNat8(),
  ).toBlob();
};

// Value for key number `i`; `salt` gives different values for the same key.
func valueOf(size : Nat, i : Nat, salt : Nat) : Blob = Array.tabulate<Nat8>(
  size,
  func(b) = ((i * 31 + b * 7 + salt * 101 + 1) % 256).toNat8(),
).toBlob();

func zeros(n : Nat) : Blob = Array.repeat<Nat8>(0, n).toBlob();

// Drive a resize to completion in batches of `batch` nodes.
func resize(m : Map.Map, new_ps : Nat, batch : Nat) : Map.Map {
  let ?state = m.beginResize(new_ps) else {
    assert false;
    loop {};
  };
  while (not Map.stepResize(state, batch)) {};
  Map.completeResize(state);
};

func indexOf(m : Map.Map, key : Blob) : Nat {
  let ?(_, i) = m.lookupLeaf(key) else {
    assert false;
    loop {};
  };
  i;
};

// The model of a map's leaf indexes: for each key number, its index (or
// null when absent) and its current value salt; the stack of freed indexes
// (top = last element); and the number of indexes ever handed out.
type Model = {
  key_size : Nat;
  value_size : Nat;
  idx : [var ?Nat];
  salt : [var Nat];
  free : List.List<Nat>;
  var fresh : Nat;
};

func newModel(key_size : Nat, value_size : Nat, keys : Nat) : Model = {
  key_size;
  value_size;
  idx = VarArray.repeat<?Nat>(null, keys);
  salt = VarArray.repeat<Nat>(0, keys);
  free = List.empty<Nat>();
  var fresh = 0;
};

// The index the next new key must get: the most recently freed one, or the
// next fresh one.
func expectedNext(model : Model) : Nat = switch (model.free.last()) {
  case (?i) i;
  case null model.fresh;
};

func noteInsert(model : Model, k : Nat, i : Nat, salt : Nat) {
  assert model.idx[k] == null;
  assert i == expectedNext(model);
  if (model.free.isEmpty()) model.fresh += 1 else ignore model.free.removeLast();
  model.idx[k] := ?i;
  model.salt[k] := salt;
};

func noteDelete(model : Model, k : Nat) {
  let ?i = model.idx[k] else {
    assert false;
    loop {};
  };
  model.free.add(i);
  model.idx[k] := null;
};

// Check the map against the model, by key and by index, and check the
// statistics that follow from it.
func checkModel(m : Map.Map, model : Model) {
  var live = 0;
  for (k in Nat_.range(0, model.idx.size())) {
    let key = keyOf(model.key_size, k);
    switch (model.idx[k]) {
      case (?i) {
        let value = valueOf(model.value_size, k, model.salt[k]);
        assert m.lookupLeaf(key) == ?(value, i);
        assert m.keyAt(i) == key;
        assert m.valueAt(i) == value;
        live += 1;
      };
      case null assert m.lookupLeaf(key) == null;
    };
  };
  assert m.size() == live;
  let stats = m.memoryStats();
  assert stats.total_leaf_count == model.fresh;
  assert stats.used_leaf_count == live;
  assert model.fresh == live + model.free.size();
};

// ─── A. The API ─────────────────────────────────────────────────────────────

do {
  let m = Map.empty({
    pointer_size = 2;
    aridity = 4;
    root_aridity = null;
    key_size = 4;
    value_size = 3;
  });

  // New keys get fresh indexes counting up from 0.
  assert m.insertLeaf("\00\00\00\01", "aaa") == (true, 0);
  assert m.insertLeaf("\00\00\00\02", "bbb") == (true, 1);
  assert m.insertLeafChecked("\00\00\00\03", "ccc") == #ok(true, 2);

  // Overwriting keeps the index and writes the value.
  assert m.insertLeaf("\00\00\00\01", "AAA") == (false, 0);
  assert m.insertLeafChecked("\00\00\00\02", "BBB") == #ok(false, 1);
  assert m.get("\00\00\00\01") == ?"AAA";
  assert m.get("\00\00\00\02") == ?"BBB";

  assert m.lookupLeaf("\00\00\00\01") == ?("AAA", 0);
  assert m.lookupLeaf("\00\00\00\03") == ?("ccc", 2);
  assert m.lookupLeaf("\00\00\00\04") == null;

  assert m.keyAt(0) == "\00\00\00\01";
  assert m.keyAt(2) == "\00\00\00\03";
  assert m.valueAt(1) == "BBB";
  assert m.valueAt(2) == "ccc";

  // setValueAt writes the value only: key, index and size are unchanged,
  // and the by-key functions see the new value.
  m.setValueAt(2, "CCC");
  assert m.valueAt(2) == "CCC";
  assert m.keyAt(2) == "\00\00\00\03";
  assert m.get("\00\00\00\03") == ?"CCC";
  assert m.lookupLeaf("\00\00\00\03") == ?("CCC", 2);
  assert m.size() == 3;

  // The other by-key writes keep the index of an existing key too.
  m.add("\00\00\00\03", "ddd");
  assert not m.insert("\00\00\00\03", "eee");
  assert m.swap("\00\00\00\03", "fff") == ?"eee";
  assert m.replace("\00\00\00\03", "ggg") == ?"fff";
  assert m.getOrAdd("\00\00\00\03", "hhh") == ?"ggg";
  assert m.addChecked("\00\00\00\03", "iii") == #ok();
  assert m.lookupLeaf("\00\00\00\03") == ?("iii", 2);
  assert m.memoryStats().total_leaf_count == 3;

  // Iteration and the by-index reads agree.
  for ((key, value) in m.entries()) {
    let i = indexOf(m, key);
    assert m.keyAt(i) == key;
    assert m.valueAt(i) == value;
  };
};

// A set (value_size = 0) whose leaves are padded up to pointer_size: the
// by-index functions read and write zero-byte values.
do {
  let s = Map.empty({
    pointer_size = 2;
    aridity = 2;
    root_aridity = null;
    key_size = 1;
    value_size = 0;
  });
  assert s.insertLeaf("\07", "") == (true, 0);
  assert s.insertLeaf("\09", "") == (true, 1);
  assert s.lookupLeaf("\09") == ?("", 1);
  assert s.keyAt(1) == "\09";
  assert s.valueAt(1) == "";
  s.setValueAt(1, "");
  assert s.keyAt(1) == "\09";
  assert s.delete("\07");
  assert s.insertLeaf("\08", "") == (true, 0);
  assert s.keyAt(0) == "\08";
};

// ─── B. Indexes are stable while their entries live ────────────────────────
//
// For several trie shapes and pointer sizes: insert N keys in pairs, delete
// a third of them (collapsing chains, so the surviving leaf pointers move
// up the trie), overwrite values by key and by index, insert new keys (which
// split chains, moving existing leaf pointers down, and reuse the freed
// leaves), and delete again. After every phase each live key still has the
// index it got when it was inserted.

do {
  let N = 400;
  let M = 200; // further keys, inserted after the first deletions
  let key_size = 4;
  let value_size = 5;
  let configs : [(Nat, Nat, ?Nat)] = [
    // (pointer_size, aridity, root_aridity)
    (2, 2, null),
    (2, 4, null),
    (3, 4, ?256),
    (4, 16, null),
    (2, 256, null),
    (5, 4, ?(4 ** 4)),
  ];
  for ((pointer_size, aridity, root_aridity) in configs.values()) {
    let m = Map.empty({
      pointer_size;
      aridity;
      root_aridity;
      key_size;
      value_size;
    });
    let model = newModel(key_size, value_size, N + M);

    for (k in Nat_.range(0, N)) {
      let (added, i) = m.insertLeaf(keyOf(key_size, k), valueOf(value_size, k, 0));
      assert added;
      assert i == k; // empty free list: fresh indexes in insertion order
      noteInsert(model, k, i, 0);
    };
    checkModel(m, model);

    // Delete every third key. In two of three pairs this deletes one key of
    // the pair and collapses the chain above the other.
    for (k in Nat_.range(0, N)) {
      if (k % 3 == 0) {
        assert m.delete(keyOf(key_size, k));
        noteDelete(model, k);
      };
    };
    checkModel(m, model);

    // Overwrite by key (every fifth live key) and by index (every seventh).
    for (k in Nat_.range(0, N)) {
      switch (model.idx[k]) {
        case (?i) {
          if (k % 5 == 0) {
            assert m.insertLeaf(keyOf(key_size, k), valueOf(value_size, k, 1)) == (false, i);
            model.salt[k] := 1;
          } else if (k % 7 == 0) {
            m.setValueAt(i, valueOf(value_size, k, 2));
            model.salt[k] := 2;
          };
        };
        case null {};
      };
    };
    checkModel(m, model);

    // Insert M new keys: they take the freed leaves, most recent first,
    // then fresh ones.
    for (k in Nat_.range(N, N + M)) {
      let (added, i) = m.insertLeaf(keyOf(key_size, k), valueOf(value_size, k, 0));
      assert added;
      noteInsert(model, k, i, 0);
    };
    checkModel(m, model);

    // Delete both keys of every fourth pair, and re-insert the deleted keys
    // of every eighth pair: a re-inserted key takes the most recently freed
    // leaf, not necessarily its old one.
    for (k in Nat_.range(0, N + M)) {
      if ((k / 2) % 4 == 0 and model.idx[k] != null) {
        assert m.take(keyOf(key_size, k)) == ?valueOf(value_size, k, model.salt[k]);
        noteDelete(model, k);
      };
    };
    checkModel(m, model);
    for (k in Nat_.range(0, N + M)) {
      if ((k / 2) % 8 == 0 and model.idx[k] == null) {
        let (added, i) = m.insertLeaf(keyOf(key_size, k), valueOf(value_size, k, 3));
        assert added;
        noteInsert(model, k, i, 3);
      };
    };
    checkModel(m, model);

    // Iteration visits exactly the live entries, each at its index.
    var count = 0;
    for ((key, value) in m.entries()) {
      let i = indexOf(m, key);
      assert m.keyAt(i) == key;
      assert m.valueAt(i) == value;
      count += 1;
    };
    assert count == m.size();
  };
};

// ─── C. Removal zeroes the leaf; freed indexes are reused LIFO ─────────────

// A hand-checked sequence.
do {
  let key_size = 4;
  let value_size = 4;
  let m = Map.empty({
    pointer_size = 2;
    aridity = 4;
    root_aridity = null;
    key_size;
    value_size;
  });
  func key(i : Nat) : Blob = keyOf(key_size, i);
  func value(i : Nat) : Blob = valueOf(value_size, i, 0);
  for (i in Nat_.range(0, 10)) {
    assert m.insertLeaf(key(i), value(i)) == (true, i);
  };

  // Free indexes 3, then 7, then 1.
  m.remove(key(3));
  assert m.delete(key(7));
  assert m.take(key(1)) == ?value(1);
  assert m.size() == 7;
  assert m.memoryStats().total_leaf_count == 10;

  // A freed leaf is zero. The free list keeps its links in the first
  // pointer_size bytes of the freed leaves; the bottom entry (3) has none,
  // so its leaf is all zero.
  assert m.keyAt(3) == zeros(key_size);
  assert m.valueAt(3) == zeros(value_size);
  assert m.valueAt(7) == zeros(value_size);
  assert m.valueAt(1) == zeros(value_size);
  for (b in Nat_.range(2, key_size)) {
    assert m.keyAt(7)[b] == 0;
    assert m.keyAt(1)[b] == 0;
  };
  assert m.lookupLeaf(key(3)) == null;

  // Overwriting a live key and looking keys up take nothing from the list.
  assert m.insertLeaf(key(5), value(50)) == (false, 5);
  assert m.lookupLeaf(key(9)) == ?(value(9), 9);

  // New keys take 1, 7, 3 (last freed first), then fresh ones. Re-inserting
  // the key that had index 3 gets the top of the list (1), not 3.
  assert m.insertLeaf(key(3), value(3)) == (true, 1);
  assert m.insertLeaf(key(100), value(100)) == (true, 7);
  assert m.insertLeaf(key(101), value(101)) == (true, 3);
  assert m.insertLeaf(key(102), value(102)) == (true, 10);
  assert m.insertLeaf(key(103), value(103)) == (true, 11);
  assert m.memoryStats().total_leaf_count == 12;

  // Interleaved: a freed index goes to the very next new key.
  assert m.delete(key(100)); // index 7
  assert m.insertLeaf(key(104), value(104)) == (true, 7);
  assert m.delete(key(0)); // index 0
  assert m.delete(key(104)); // index 7
  assert m.insertLeaf(key(105), value(105)) == (true, 7);
  assert m.insertLeaf(key(106), value(106)) == (true, 0);
  assert m.insertLeaf(key(107), value(107)) == (true, 12);
  assert m.keyAt(0) == key(106);
  assert m.keyAt(7) == key(105);
};

// A random walk against the model, through every insertion and removal
// path. The insertion paths that do not return the index are checked via
// `lookupLeaf`.
do {
  let K = 300; // key numbers
  let STEPS = 4000;
  let key_size = 3;
  let value_size = 2;
  let rng = Seiran128.new(7);
  let configs : [(Nat, Nat)] = [(2, 2), (2, 4), (3, 16), (4, 256)];
  for ((pointer_size, aridity) in configs.values()) {
    let m = Map.empty({
      pointer_size;
      aridity;
      root_aridity = null;
      key_size;
      value_size;
    });
    let model = newModel(key_size, value_size, K);
    for (step in Nat_.range(0, STEPS)) {
      let r = rng.next().toNat();
      let k = r % K;
      let op = (r / K) % 8;
      let key = keyOf(key_size, k);
      let value = valueOf(value_size, k, step);
      switch (model.idx[k]) {
        case null {
          let expected = expectedNext(model);
          let i = switch op {
            case 0 m.insertLeaf(key, value).1;
            case 1 switch (m.insertLeafChecked(key, value)) {
              case (#ok(_, i)) i;
              case (#err _) { assert false; 0 };
            };
            case 2 { m.add(key, value); indexOf(m, key) };
            case 3 { assert m.insert(key, value); indexOf(m, key) };
            case 4 { assert m.swap(key, value) == null; indexOf(m, key) };
            case 5 { assert m.getOrAdd(key, value) == null; indexOf(m, key) };
            case 6 { assert m.addChecked(key, value) == #ok(); indexOf(m, key) };
            case _ {
              assert m.insertChecked(key, value) == #ok(true);
              indexOf(m, key);
            };
          };
          assert i == expected;
          noteInsert(model, k, i, step);
        };
        case (?i) {
          switch op {
            case 0 m.remove(key);
            case 1 assert m.delete(key);
            case 2 assert m.take(key) == ?valueOf(value_size, k, model.salt[k]);
            case 3 {
              // overwrite by index; stays live
              m.setValueAt(i, value);
              model.salt[k] := step;
            };
            case 4 {
              // overwrite by key; stays live
              assert m.insertLeaf(key, value) == (false, i);
              model.salt[k] := step;
            };
            case _ m.remove(key);
          };
          if (op != 3 and op != 4) noteDelete(model, k);
        };
      };
    };
    checkModel(m, model);
  };
};

// ─── D. Indexes survive a pointer-size resize ──────────────────────────────
//
// Fill a map, free some leaves so the free list is non-empty, then resize
// through a sequence of pointer sizes. After each resize: every live key has
// its old index, key and value; the statistics are unchanged; and the next
// new key takes the top of the free list, so the list kept its order.
// Finally, drain the free list and check that fresh indexes follow.

func resizeWalk(key_size : Nat, value_size : Nat, aridity : Nat, start_ps : Nat, steps : [(Nat, Nat)], N : Nat) {
  var m = Map.empty({
    pointer_size = start_ps;
    aridity;
    root_aridity = null;
    key_size;
    value_size;
  });
  // Keys for one insert per step, then enough to drain the free list (about
  // N / 3 entries) and take a few fresh indexes.
  let extra = steps.size() + N / 3 + 5;
  let model = newModel(key_size, value_size, N + extra);
  for (k in Nat_.range(0, N)) {
    let (_, i) = m.insertLeaf(keyOf(key_size, k), valueOf(value_size, k, 0));
    noteInsert(model, k, i, 0);
  };
  // Free leaves in an order unrelated to their indexes: several thirds of
  // the keys, highest numbers first.
  var k = N;
  while (k > 0) {
    k -= 1;
    if (k % 3 == 1) {
      assert m.delete(keyOf(key_size, k));
      noteDelete(model, k);
    };
  };
  checkModel(m, model);
  assert model.free.size() > steps.size();

  var next = N; // next unused key number
  for ((new_ps, batch) in steps.values()) {
    let stats = m.memoryStats();
    m := resize(m, new_ps, batch);
    assert m.pointer_size == new_ps;
    checkModel(m, model);
    let after = m.memoryStats();
    assert after.total_leaf_count == stats.total_leaf_count;
    assert after.used_leaf_count == stats.used_leaf_count;
    assert after.leaves_region_pages == stats.leaves_region_pages;

    // The next new key takes the top of the free list.
    let (added, i) = m.insertLeaf(keyOf(key_size, next), valueOf(value_size, next, 0));
    assert added;
    noteInsert(model, next, i, 0);
    next += 1;
    checkModel(m, model);
  };

  // Drain the rest of the free list, then fresh indexes follow.
  while (next < N + extra) {
    let (added, i) = m.insertLeaf(keyOf(key_size, next), valueOf(value_size, next, 0));
    assert added;
    noteInsert(model, next, i, 0);
    next += 1;
  };
  assert model.free.isEmpty();
  checkModel(m, model);
};

// Shrink and grow with key_size >= every pointer size involved.
// (new pointer size, batch size)
resizeWalk(4, 4, 4, 4, [(2, 7), (3, 1), (8, 1000), (4, 13), (2, 5)], 600);
resizeWalk(4, 6, 16, 2, [(3, 2), (5, 64), (6, 3), (2, 1)], 500);

// key_size = 2 < 4 = the grown pointer size: the free-list links grow from
// the key bytes into the first value bytes, which the removal zeroed.
// (keyOf allows at most 512 keys of 2 bytes.)
resizeWalk(2, 4, 4, 2, [(4, 9), (6, 1), (3, 100), (2, 4)], 300);

// A padded set: key_size 1 + value_size 1 = leaf_size 2 = pointer_size, so
// the links fill the whole leaf. Only shrinking to 1 (a test-only pointer
// size) keeps leaf_size, so it shrinks and grows back.
do {
  var m = Map.empty({
    pointer_size = 2;
    aridity = 2;
    root_aridity = null;
    key_size = 1;
    value_size = 1;
  });
  for (i in Nat_.range(0, 40)) {
    assert m.insertLeaf([(i * 5).toNat8()].toBlob(), [i.toNat8()].toBlob()) == (true, i);
  };
  assert m.delete("\0a"); // key 2 * 5, index 2
  assert m.delete("\23"); // key 7 * 5, index 7
  m := resize(m, 1, 3);
  for (i in Nat_.range(0, 40)) {
    if (i != 2 and i != 7) {
      let key = [(i * 5).toNat8()].toBlob();
      assert m.lookupLeaf(key) == ?([i.toNat8()].toBlob(), i);
      assert m.keyAt(i) == key;
    };
  };
  m := resize(m, 2, 3);
  assert m.insertLeaf("\ff", "\01") == (true, 7);
  assert m.insertLeaf("\fe", "\02") == (true, 2);
  assert m.insertLeaf("\fd", "\03") == (true, 40);
  for (i in Nat_.range(0, 40)) {
    if (i != 2 and i != 7) {
      let key = [(i * 5).toNat8()].toBlob();
      assert m.lookupLeaf(key) == ?([i.toNat8()].toBlob(), i);
    };
  };
};

// ─── E. A stale setValueAt cannot damage the map ───────────────────────────
//
// For configurations with key_size < pointer_size, where free-list links
// `pointer_size` bytes wide would reach into the value: free many leaves,
// write all-ones values through their (stale) indexes, resize, write again,
// then insert new keys. They must take the freed leaves in LIFO order, and
// every live entry must be intact.

func staleWrites(key_size : Nat, value_size : Nat, pointer_size : Nat, resize_to : ?Nat, N : Nat) {
  var m = Map.empty({
    pointer_size;
    aridity = 4;
    root_aridity = null;
    key_size;
    value_size;
  });
  let total = N + 2 * (N / 3) + 5; // enough keys to drain the free list
  let model = newModel(key_size, value_size, total);
  for (k in Nat_.range(0, N)) {
    let (_, i) = m.insertLeaf(keyOf(key_size, k), valueOf(value_size, k, 0));
    noteInsert(model, k, i, 0);
  };
  // Free two keys in three, from the top, so the list is deep and its
  // order unrelated to the indexes.
  var k = N;
  while (k > 0) {
    k -= 1;
    if (k % 3 != 0) {
      assert m.delete(keyOf(key_size, k));
      noteDelete(model, k);
    };
  };
  let ones = Array.repeat<Nat8>(0xff, value_size).toBlob();
  for (i in model.free.values()) m.setValueAt(i, ones);
  checkModel(m, model);

  switch resize_to {
    case (?ps) {
      m := resize(m, ps, 3);
      checkModel(m, model);
      for (i in model.free.values()) m.setValueAt(i, ones);
    };
    case null {};
  };

  // The freed leaves are reused LIFO, then fresh ones follow.
  for (k in Nat_.range(N, total)) {
    let (added, i) = m.insertLeaf(keyOf(key_size, k), valueOf(value_size, k, 0));
    assert added;
    noteInsert(model, k, i, 0);
  };
  assert model.free.isEmpty();
  checkModel(m, model);

  // A write through a stale index whose leaf was reused hits the new entry.
  let old = (N - 1 : Nat); // live, k % 3 == 0 for N = 3j + 1
  let ?i = model.idx[old] else {
    assert false;
    loop {};
  };
  assert m.delete(keyOf(key_size, old));
  noteDelete(model, old);
  let (_, j) = m.insertLeaf(keyOf(key_size, old), valueOf(value_size, old, 9));
  noteInsert(model, old, j, 9);
  assert j == i; // the most recently freed leaf: its own
  m.setValueAt(i, ones);
  assert m.get(keyOf(key_size, old)) == ?ones;
  model.salt[old] := 0;
  m.setValueAt(i, valueOf(value_size, old, 0));
  checkModel(m, model);
};

// (key_size, value_size, pointer_size, resize to, N); N = 3j + 1.
staleWrites(1, 3, 2, ?4, 148); // link width 1; leaf_size 4
staleWrites(1, 1, 4, null, 148); // width 1; leaf padded to 4 bytes
staleWrites(2, 4, 4, ?6, 301); // width 2 at pointer sizes 4 and 6
staleWrites(2, 6, 2, ?4, 301); // width 2 = pointer_size, then 2 < 4
staleWrites(3, 5, 4, ?8, 301);
staleWrites(7, 3, 8, null, 301); // width 7, the only 7-byte links
staleWrites(4, 4, 2, ?4, 301); // key_size >= pointer_size throughout

// ─── F. Maps from 0.2.1 or earlier ─────────────────────────────────────────
//
// Versions up to 0.2.1 built the leaf free list with links `pointer_size` bytes
// wide. Such a map keeps that width until its next resize. Its links agree
// byte for byte with the narrow ones (the bytes past key_size are zero), and
// the resize switches the list to the narrow width; from then on a stale
// `setValueAt` cannot reach the links.

func legacyWalk(key_size : Nat, value_size : Nat, pointer_size : Nat, resize_to : Nat, N : Nat) {
  let fresh = Map.empty({
    pointer_size;
    aridity = 4;
    root_aridity = null;
    key_size;
    value_size;
  });
  // The map as 0.2.1 would have created it.
  var m : Map.Map = {
    fresh with
    empty_leaves_list = LinkedList.empty(0, fresh.leaf_size, pointer_size.toNat64());
    var leaf_count = fresh.leaf_count;
    var node_count = fresh.node_count;
    var nodes_region = fresh.nodes_region;
    var nodes_freeSpace = fresh.nodes_freeSpace;
    var leaves_region = fresh.leaves_region;
    var leaves_freeSpace = fresh.leaves_freeSpace;
  };
  assert fresh.empty_leaves_list.pointer_size == Nat_.min(key_size, pointer_size);
  assert m.empty_leaves_list.pointer_size == pointer_size;

  let total = N + 2 * (N / 3) + 5;
  let model = newModel(key_size, value_size, total);
  for (k in Nat_.range(0, N)) {
    let (_, i) = m.insertLeaf(keyOf(key_size, k), valueOf(value_size, k, 0));
    noteInsert(model, k, i, 0);
  };
  var k = N;
  while (k > 0) {
    k -= 1;
    if (k % 3 != 0) {
      assert m.delete(keyOf(key_size, k));
      noteDelete(model, k);
    };
  };
  // The wide links leave the value bytes of every free leaf zero, as the
  // narrow ones do.
  for (i in model.free.values()) assert m.valueAt(i) == zeros(value_size);
  checkModel(m, model);

  m := resize(m, resize_to, 3);
  assert m.empty_leaves_list.pointer_size == Nat_.min(key_size, resize_to);
  checkModel(m, model);
  let ones = Array.repeat<Nat8>(0xff, value_size).toBlob();
  for (i in model.free.values()) m.setValueAt(i, ones);

  // The links written by the old width are read by the new one: the freed
  // leaves come back LIFO, then fresh ones follow.
  for (k in Nat_.range(N, total)) {
    let (added, i) = m.insertLeaf(keyOf(key_size, k), valueOf(value_size, k, 0));
    assert added;
    noteInsert(model, k, i, 0);
  };
  assert model.free.isEmpty();
  checkModel(m, model);
};

// (key_size, value_size, pointer_size, resize to, N); N = 3j + 1.
legacyWalk(2, 6, 4, 8, 301); // links 4 wide, then 2
legacyWalk(1, 3, 2, 4, 148); // links 2 wide, then 1
legacyWalk(3, 5, 4, 6, 301); // links 4 wide, then 3

// ─── G. Every pointer-size resize ───────────────────────────────────────────
//
// For every ordered pair of pointer sizes and a range of key and value
// sizes: a map with freed leaves, written to through their stale indexes,
// is resized, refilled, freed again and resized back. A resize that would
// change `leaf_size` (a padded set growing) is refused and changes nothing.
// After every step: each live key keeps its index, key and value; the free
// list's links are `min(pointer_size, key_size)` bytes wide; iteration sees
// exactly the live entries (no phantom entries after a shrink); and new
// keys take the freed leaves LIFO, then fresh ones. Only even key numbers
// are used, so keys spread over the trie without chains of single-child
// nodes, and pointer size 1 (128 addresses) holds them.

func iterated(m : Map.Map) : Nat {
  var n = 0;
  for (_ in m.keys()) n += 1;
  n;
};

func checkAll(m : Map.Map, model : Model) {
  checkModel(m, model);
  assert iterated(m) == m.size();
  assert m.empty_leaves_list.pointer_size == Nat_.min(m.pointer_size, model.key_size);
};

func resizeRoundTrip(key_size : Nat, value_size : Nat, from : Nat, to : Nat) {
  let N = if (key_size == 1 or from == 1 or to == 1) 70 else 100;
  let total = N + 2 * (N / 3) + 5;
  let model = newModel(key_size, value_size, 2 * total); // key numbers 2t
  var m = Map.empty({
    pointer_size = from;
    aridity = 4;
    root_aridity = null;
    key_size;
    value_size;
  });
  func insert(t : Nat, salt : Nat) {
    let (added, i) = m.insertLeaf(keyOf(key_size, 2 * t), valueOf(value_size, 2 * t, salt));
    assert added;
    noteInsert(model, 2 * t, i, salt);
  };
  func delete(t : Nat) {
    assert m.delete(keyOf(key_size, 2 * t));
    noteDelete(model, 2 * t);
  };
  let ones = Array.repeat<Nat8>(0xff, value_size).toBlob();
  func staleWrites() {
    for (i in model.free.values()) m.setValueAt(i, ones);
  };

  for (t in Nat_.range(0, N)) insert(t, 0);
  var t = N;
  while (t > 0) {
    t -= 1;
    if (t % 3 != 0) delete(t);
  };
  staleWrites();
  checkAll(m, model);

  if (to > Nat_.max(key_size + value_size, from)) {
    switch (m.beginResize(to)) {
      case null {};
      case _ assert false;
    };
    checkAll(m, model);
    return;
  };

  m := resize(m, to, 3);
  checkAll(m, model);
  staleWrites();
  for (t in Nat_.range(N, total)) insert(t, 0);
  assert model.free.isEmpty();
  checkAll(m, model);

  // Free every fourth key again, resize back, and reuse the leaves.
  t := total;
  while (t > 0) {
    t -= 1;
    if (t % 4 == 1 and model.idx[2 * t] != null) delete(t);
  };
  staleWrites();
  m := resize(m, from, 3);
  checkAll(m, model);
  staleWrites();
  for (t in Nat_.range(0, total)) {
    if (t % 4 == 1 and model.idx[2 * t] == null) insert(t, 1);
  };
  assert model.free.isEmpty();
  checkAll(m, model);
};

let pointerSizes = [1, 2, 3, 4, 5, 6, 8];
// (key_size, value_size); value_size 0 is a set, padded to pointer_size.
for ((key_size, value_size) in [(1, 0), (1, 3), (2, 0), (2, 6), (3, 5), (4, 4), (5, 1), (7, 3), (8, 0), (8, 2)].values()) {
  for (from in pointerSizes.values()) {
    for (to in pointerSizes.values()) {
      if (from != to) resizeRoundTrip(key_size, value_size, from, to);
    };
  };
};

// The boundary: pointer size 1 addresses 128 leaves. A map with exactly 128
// leaves shrinks to it and is then full; with 129 the shrink is refused.
do {
  let key_size = 1;
  let value_size = 1;
  let model = newModel(key_size, value_size, 256);
  var m = Map.empty({
    pointer_size = 2;
    aridity = 4;
    root_aridity = null;
    key_size;
    value_size;
  });
  for (t in Nat_.range(0, 128)) {
    let (_, i) = m.insertLeaf(keyOf(key_size, 2 * t), valueOf(value_size, 2 * t, 0));
    noteInsert(model, 2 * t, i, 0);
  };
  let extra = keyOf(key_size, 1);
  let (_, i) = m.insertLeaf(extra, valueOf(value_size, 1, 0));
  noteInsert(model, 1, i, 0);
  switch (m.beginResize(1)) {
    case null {};
    case _ assert false;
  };
  // Removing a key frees a leaf but does not lower `total_leaf_count`.
  assert m.delete(extra);
  noteDelete(model, 1);
  switch (m.beginResize(1)) {
    case null {};
    case _ assert false;
  };
  checkAll(m, model);

  // A fresh map with exactly 128 leaves: the highest index, 127, fits.
  let model2 = newModel(key_size, value_size, 256);
  m := Map.empty({
    pointer_size = 2;
    aridity = 4;
    root_aridity = null;
    key_size;
    value_size;
  });
  for (t in Nat_.range(0, 128)) {
    let (_, i) = m.insertLeaf(keyOf(key_size, 2 * t), valueOf(value_size, 2 * t, 0));
    noteInsert(model2, 2 * t, i, 0);
  };
  m := resize(m, 1, 5);
  checkAll(m, model2);
  assert m.insertLeafChecked(extra, valueOf(value_size, 1, 0)) == #err(#LimitExceeded);
  // A freed leaf is reused even when the map is full.
  assert m.delete(keyOf(key_size, 254));
  noteDelete(model2, 254);
  let (added, j) = m.insertLeaf(extra, valueOf(value_size, 1, 0));
  assert added;
  noteInsert(model2, 1, j, 0);
  assert j == 127;
  checkAll(m, model2);
};
