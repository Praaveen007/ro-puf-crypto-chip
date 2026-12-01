## PYNQ-Z2 pins for the PUF security chip prototype.
## Pin numbers follow the PYNQ-Z2 master XDC / pinout (verify against your
## board's official master constraints before the first power-up).

## SW0 = factory / enrollment pin (up = factory mode)
set_property -dict {PACKAGE_PIN M20 IOSTANDARD LVCMOS33} [get_ports factory_sw]

## LD0 key valid, LD1 tamper, LD2 debug unlocked, LD3 busy
set_property -dict {PACKAGE_PIN R14 IOSTANDARD LVCMOS33} [get_ports {led[0]}]
set_property -dict {PACKAGE_PIN P14 IOSTANDARD LVCMOS33} [get_ports {led[1]}]
set_property -dict {PACKAGE_PIN N16 IOSTANDARD LVCMOS33} [get_ports {led[2]}]
set_property -dict {PACKAGE_PIN M14 IOSTANDARD LVCMOS33} [get_ports {led[3]}]

## PMOD JA: JA1 = SCK, JA2 = MOSI, JA3 = MISO, JA4 = CS_N (3.3 V MCU only)
set_property -dict {PACKAGE_PIN Y18 IOSTANDARD LVCMOS33} [get_ports spi_sck]
set_property -dict {PACKAGE_PIN Y19 IOSTANDARD LVCMOS33} [get_ports spi_mosi]
set_property -dict {PACKAGE_PIN Y16 IOSTANDARD LVCMOS33} [get_ports spi_miso]
set_property -dict {PACKAGE_PIN Y17 IOSTANDARD LVCMOS33} [get_ports spi_cs_n]
set_property PULLUP true [get_ports spi_cs_n]
set_property PULLDOWN true [get_ports spi_sck]

## asynchronous board I/O (synchronised inside the design)
set_false_path -from [get_ports {factory_sw spi_sck spi_mosi spi_cs_n}]
set_false_path -to   [get_ports {led[*] spi_miso}]
