"""Offline structural and handoff checks; not a routed-netlist or hardware proof."""
import hashlib
import json
from pathlib import Path
import re
import struct
import sys
import xml.etree.ElementTree as ET


def require(condition, message):
    if not condition:
        raise ValueError(message)


def check_bitstream(data):
    def integer(offset, size):
        require(offset + size <= len(data), "truncated bitstream header")
        return int.from_bytes(data[offset:offset + size], "big")

    offset = 2 + integer(0, 2)
    require(data[offset:offset + 2] == b"\x00\x01", "invalid bitstream header")
    offset += 2
    metadata = {}
    for tag in "abcde":
        require(data[offset:offset + 1] == tag.encode(), "unexpected header field")
        offset += 1
        size = 4 if tag == "e" else 2
        length = integer(offset, size)
        offset += size
        require(offset + length <= len(data), "truncated bitstream field")
        if tag == "e":
            payload = data[offset:offset + length]
            require(offset + length == len(data), "trailing bitstream bytes")
        else:
            metadata[tag] = data[offset:offset + length].rstrip(b"\x00").decode()
        offset += length
    require(metadata["b"] == "7z010clg400", "wrong FPGA/package header")
    sync = payload.index(bytes.fromhex("aa995566"))
    body = payload[sync + 4:]
    require(len(body) % 4 == 0, "unaligned configuration packets")
    words = struct.unpack(">" + str(len(body) // 4) + "I", body)
    offset, register = 0, None
    ids, frame_words, crc_writes = [], 0, 0
    while offset < len(words):
        header = words[offset]
        offset += 1
        kind, opcode = header >> 29, (header >> 27) & 3
        if kind == 1:
            register, count = (header >> 13) & 0x3fff, header & 0x7ff
        elif kind == 2:
            require(register is not None, "type-2 packet without register")
            count = header & 0x7ffffff
        else:
            require(header in (0, 0xffffffff), "invalid packet type")
            continue
        require(offset + count <= len(words), "truncated configuration packet")
        if opcode == 2:
            if register == 12:
                ids.extend(words[offset:offset + count])
            if register == 2:
                frame_words += count
            if register == 0:
                crc_writes += count
        offset += count
    require(ids == [0x03722093], "wrong configuration IDCODE")
    require(frame_words > 500000 and crc_writes > 0, "missing frame/CRC writes")


def check_variant(directory):
    variant = directory.name
    manifest = json.loads((directory / "manifest.json").read_text())
    for name, digest in manifest["files"].items():
        require(hashlib.sha256((directory / name).read_bytes()).hexdigest() == digest,
                f"{variant}: changed upstream bytes: {name}")
    check_bitstream((directory / "fpga.bit").read_bytes())
    root = ET.parse(directory / "hardware.hwh").getroot()
    info = root.find("SYSTEMINFO").attrib
    require((info["DEVICE"], info["PACKAGE"]) == ("7z010", "clg400"), "wrong handoff target")
    params = {e.attrib["NAME"]: e.attrib["VALUE"]
              for e in root.iter("PARAMETER") if "VALUE" in e.attrib}
    expected = {
        "PCW_DDR_RAM_HIGHADDR": "0x0FFFFFFF",
        "PCW_UIPARAM_DDR_BUS_WIDTH": "16 Bit",
        "PCW_EN_SDIO0": "1",
        "PCW_SD0_SD0_IO": "MIO 40 .. 45",
        "PCW_UART1_UART1_IO": "MIO 24 .. 25",
        "PCW_ENET0_ENET0_IO": "EMIO",
        "PCW_ENET0_GRP_MDIO_IO": "EMIO",
        "PCW_ENET0_PERIPHERAL_CLKSRC": "External",
        "PCW_ENET0_PERIPHERAL_ENABLE": "1",
        "PCW_FPGA_FCLK3_ENABLE": "1" if variant == "no-crystal" else "0",
    }
    for key, value in expected.items():
        require(params[key] == value, f"{variant}: unexpected {key}")
    ports = {e.attrib["NAME"]: e for e in root.findall("EXTERNALPORTS/PORT")}
    if variant == "no-crystal":
        require(params["PCW_CLK3_FREQ"] == "25000000", "wrong PHY clock rate")
        require(params["PCW_ACT_FPGA3_PERIPHERAL_FREQMHZ"] == "25.000000", "wrong actual PHY clock")
        require(params["PCW_FCLK3_PERIPHERAL_CLKSRC"] == "IO PLL", "wrong clock parent")
        require(int(params["PCW_IOPLL_CTRL_FBDIV"]) == 42, "wrong IO PLL")
        port = ports["FCLK_CLK3_0"]
        require(port.attrib["DIR"] == "O" and port.attrib["CLKFREQUENCY"] == "25000000",
                "missing external PHY clock output")
        require(port.find("CONNECTIONS/CONNECTION").attrib["PORT"] == "FCLK_CLK3",
                "PHY clock output is not connected to FCLK3")
        prefix, rx, tx, mdc, mdio = "enet0_gmii_", "ENET0_GMII_RX_CLK_0", "ENET0_GMII_TX_CLK_0", "MDIO_ETHERNET_0_0_mdc", "MDIO_ETHERNET_0_0_mdio_io"
        enable, dv = "ENET0_GMII_TX_EN_0[0]", "ENET0_GMII_RX_DV_0"
    else:
        require(not any("FCLK" in p for p in ports), "unexpected fabric clock output")
        prefix, rx, tx, mdc, mdio = "enet0_mii_", "enet0_mii_rx_clk", "enet0_mii_tx_clk", "enet0_mdio_mdc", "enet0_mdio_mdio_io"
        enable, dv = "enet0_mii_tx_en[0]", "enet0_mii_rx_dv"
    for name, psport in ((rx, "ENET0_GMII_RX_CLK"), (tx, "ENET0_GMII_TX_CLK")):
        require(ports[name].find("CONNECTIONS/CONNECTION").attrib["PORT"] == psport,
                "Ethernet clock disconnected from PS7")
    # Check the documented physical MII/MDIO pin contract, without executing Tcl.
    pins = {}
    for line in (directory / "pins.xdc").read_text().splitlines():
        match = re.fullmatch(r"set_property PACKAGE_PIN (\w+) \[get_ports (.+)\]", line)
        if match:
            pins[match[2].strip("{}")] = match[1]
    expected_pins = {rx: "U14", tx: "U15", enable: "W19", dv: "W16", mdc: "W15", mdio: "Y14"}
    expected_pins.update({prefix + f"rxd[{i}]": p for i, p in enumerate(("Y16", "V16", "V17", "Y17"))})
    expected_pins.update({prefix + f"txd[{i}]": p for i, p in enumerate(("W18", "Y18", "V18", "Y19"))})
    if variant == "no-crystal":
        expected_pins["FCLK_CLK3_0"] = "U18"
    else:
        require("U18" not in pins.values(), "crystal design drives the PHY clock input")
    for port, pin in expected_pins.items():
        require(pins.get(port) == pin, f"{variant}: wrong pin for {port}")
    print(variant + ": hashes, FPGA header/IDCODE/packets, PS handoff and pin contract PASS")


if __name__ == "__main__":
    assets = Path(sys.argv[1]) if len(sys.argv) > 1 else Path(__file__).parent
    for variant in ("no-crystal", "with-crystal"):
        check_variant(assets / variant)
