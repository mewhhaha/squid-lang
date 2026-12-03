type Tree =
  | { kind: "leaf"; value: number }
  | { kind: "branch"; left: Tree; right: Tree };

function mapTree(t: Tree, k: number): void {
  if (t.kind === "leaf") {
    t.value *= k;
  } else {
    mapTree(t.left, k);
    mapTree(t.right, k);
  }
}

function scale(items: number[], k: number): number[] {
  for (let i = 0; i < items.length; i++) {
    items[i] *= k;
  }
  items.push(k);
  return items;
}
