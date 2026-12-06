// @testmode replica
//
// `Map.keyAt`, `valueAt` and `setValueAt` trap on an index that was never
// handed out (`index >= memoryStats().total_leaf_count`), and `setValueAt`
// traps on a value of the wrong size. A trap is only observable across a
// message boundary, so this test is an actor that calls itself; mops
// deploys it and calls `runTests`.

import Map "../src/Map";

persistent actor {
  let m = Map.empty({
    pointer_size = 2;
    aridity = 4;
    root_aridity = null;
    key_size = 2;
    value_size = 2;
  });

  public func keyAt(i : Nat) : async Blob { m.keyAt(i) };
  public func valueAt(i : Nat) : async Blob { m.valueAt(i) };
  public func setValueAt(i : Nat, value : Blob) : async () {
    m.setValueAt(i, value);
  };

  // Each `try` below expects the call to trap. If it returns instead,
  // `assert false` traps `runTests` itself, and the test fails.
  public func runTests() : async () {
    // An empty map has no valid index.
    try { ignore await keyAt(0); assert false } catch _ {};
    try { ignore await valueAt(0); assert false } catch _ {};
    try { await setValueAt(0, "vv"); assert false } catch _ {};

    assert m.insertLeaf("k0", "v0") == (true, 0);
    assert m.insertLeaf("k1", "v1") == (true, 1);
    assert m.insertLeaf("k2", "v2") == (true, 2);
    assert m.delete("k2"); // index 2 is freed but stays in range

    // In range, including the freed index: no trap.
    assert (await keyAt(1)) == "k1";
    assert (await valueAt(1)) == "v1";
    ignore await keyAt(2);
    ignore await valueAt(2);

    // At and beyond total_leaf_count (3): trap.
    try { ignore await keyAt(3); assert false } catch _ {};
    try { ignore await valueAt(3); assert false } catch _ {};
    try { await setValueAt(3, "vv"); assert false } catch _ {};
    try { ignore await keyAt(2 ** 64); assert false } catch _ {};

    // Wrong value size: trap.
    try { await setValueAt(1, "v"); assert false } catch _ {};
    try { await setValueAt(1, "vvv"); assert false } catch _ {};

    // The trapped calls changed nothing.
    assert m.size() == 2;
    assert m.get("k0") == ?"v0";
    assert m.get("k1") == ?"v1";
    assert m.memoryStats().total_leaf_count == 3;

    // A valid call still works.
    await setValueAt(1, "w1");
    assert m.get("k1") == ?"w1";
  };
};
