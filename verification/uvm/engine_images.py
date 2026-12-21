"""Assemble the existing demo programs for the UVM programming agent."""
from pathlib import Path
from verification.run_regression import PROGRAMS, assemble_image


def main():
    out = Path("obj_dir/uvm_engine")
    out.mkdir(parents=True, exist_ok=True)
    for name in ("host_spi", "host_uart", "host_i2c"):
        assemble_image(PROGRAMS / f"{name}.asm", out / f"{name}.hex")


if __name__ == "__main__":
    main()
