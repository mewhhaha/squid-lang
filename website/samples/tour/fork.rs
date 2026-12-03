fn score(board: &[u32]) -> u32 {
    board.iter().map(|cell| cell * cell).sum()
}

// Scores a move without keeping it.
fn preview(board: &mut [u32], at: usize) -> u32 {
    if at >= board.len() {
        return score(board);
    }
    board[at] += 1;
    let points = score(board);
    // Undo by hand, one line for every edit above.
    board[at] -= 1;
    points
}
