// Follow the actual cockpit linkage. A late cut to another camera,
// a held lever and an instantaneous replay seek are all silent.
export class Levers {
  // Zero is the reverse gate. Negative means no prior sample.
  #gear = -1;
  #neutral = -1;
  #pulled = false;
  lift = false;
  gate = 0;
  brake = 0;
  second = false;

  read(pose: Float32Array, pedals: number, jump: boolean) {
    const from = pose[24]!;
    const to = pose[25]!;
    const travel = pose[26]!;
    const seated = travel >= 0.53;
    const gear = seated ? to : from;
    // The hand leaves the old slot first. The second knock is when
    // the lever seats in the next slot, even in a run of downshifts.
    const taking = pose[27]! > 0.84 && pose[pedals]! < 0.14;
    const neutral = taking && !seated && from !== to ? to : -1;
    const pulled = pose[pedals + 1]! > (this.#pulled ? 0.22 : 0.32);
    const live = !jump && this.#gear >= 0;
    this.lift = live && neutral >= 0 && neutral !== this.#neutral;
    this.gate = live && seated && this.#gear === from ? Math.sign(to - from) : 0;
    this.brake = live ? Number(pulled) - Number(this.#pulled) : 0;
    if (jump) this.second = false;
    else if (this.brake > 0) this.second = !this.second;
    this.#neutral = neutral;
    this.#gear = gear;
    this.#pulled = pulled;
  }
}
