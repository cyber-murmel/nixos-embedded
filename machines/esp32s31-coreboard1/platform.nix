# The target platform of the userland of the ESP32-S31 (hart 1, rv32ima, no FPU, ilp32, musl).
# Shared by pkgs/default.nix (the cross package set) and the NixOS machine.
{
  config = "riscv32-unknown-linux-musl";
  gcc = {
    arch = "rv32ima_zicsr_zifencei";
    abi = "ilp32";
  };
}
