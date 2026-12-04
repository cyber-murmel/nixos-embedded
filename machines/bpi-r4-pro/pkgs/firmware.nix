{ runCommand, linux-firmware }:

let
  files = [
    # Aeonsemi AS21010P 10G PHYs (8X variant), see firmware-name in the 8x DTS
    "aeonsemi/as21x1x_fw.bin"
    # MT7988 internal 2.5G PHY
    "mediatek/mt7988/i2p5ge-phy-pmb.bin"
  ];
in
runCommand "bpi-r4-pro-firmware" { passthru = { inherit files; }; } ''
  for f in ${toString files}; do
    install -Dm444 ${linux-firmware}/lib/firmware/$f $out/lib/firmware/$f
  done
''
