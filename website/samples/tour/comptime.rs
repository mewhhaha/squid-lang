// Declares the struct and its encoder in one go.
macro_rules! record {
    (struct $name:ident {
        $( $(#[id($id:literal)])? $field:ident: $ty:ty, )*
    }) => {
        struct $name { $( $field: $ty, )* }

        impl $name {
            fn encode_fields(&self) -> Vec<u32> {
                let mut out = Vec::new();
                $( $( out.push($id); out.push(self.$field); )? )*
                out
            }
        }
    };
}

record! {
    struct Player {
        #[id(10)] id: u32,
        #[id(20)] hp: u32,
        cached_score: u32,
    }
}

fn main() {
    let player = Player { id: 7, hp: 100, cached_score: 0 };
    println!("{:?}", player.encode_fields()); // [10, 7, 20, 100]
}
