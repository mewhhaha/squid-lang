enum Tree {
    Leaf(u32),
    Branch(Box<Tree>, Box<Tree>),
}

fn map_tree(t: &mut Tree, k: u32) {
    match t {
        Tree::Leaf(n) => *n *= k,
        Tree::Branch(l, r) => {
            map_tree(l, k);
            map_tree(r, k);
        }
    }
}

fn scale(mut items: Vec<f32>, k: f32) -> Vec<f32> {
    for item in &mut items {
        *item *= k;
    }
    items.push(k);
    items
}
