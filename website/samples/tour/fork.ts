function score(board: number[]): number {
  let total = 0;
  for (const cell of board) {
    total += cell * cell;
  }
  return total;
}

// Scores a move without keeping it.
function preview(board: number[], at: number): number {
  if (at >= board.length) {
    return score(board);
  }
  board[at] += 1;
  const points = score(board);
  // Undo by hand, one line for every edit above.
  board[at] -= 1;
  return points;
}
