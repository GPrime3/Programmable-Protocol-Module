"""Small architectural examples with literal words and independent expectations."""
import unittest

from cpu import ProtocolCPU
from .engine_model import Drive, Engine


class ArchitectureTests(unittest.TestCase):
    def test_pc_boundary(self):
        # Each tuple gives the instruction at 255, initial Z and PC after each edge.
        for word, z, pcs in ((0x0000, 0, [0]),      # NOP
                             (0x7407, 0, [0]),      # BZ fallthrough
                             (0x7807, 1, [0]),      # BNZ fallthrough
                             (0x7407, 1, [7]),      # taken BZ
                             (0x5003, 0, [255, 255, 0]),  # WAIT 3
                             (0x0200, 0, [255])):   # HALT
            with self.subTest(word=hex(word), z=z):
                cpu = ProtocolCPU()
                cpu.pc, cpu.z_flag = 255, z
                cpu.instruction_memory[255] = word
                cpu.instruction_memory[0] = 0x102a
                for pc in pcs:
                    cpu.step()
                    self.assertEqual(cpu.pc, pc)
                self.assertEqual(cpu.halted, word == 0x0200)
                if pcs[-1] == 0:
                    cpu.step()
                    self.assertEqual((cpu.pc, cpu.registers[0]), (1, 42))

    def test_in_then_branch(self):
        # IN R2, 0x24 followed by BZ 7. Start with the opposite flag.
        for pins, value, z, target in ((0xdb, 0, 1, 7), (0xff, 0x24, 0, 2),
                                        (0x84, 4, 0, 2)):
            with self.subTest(pins=hex(pins)):
                cpu = ProtocolCPU()
                cpu.registers[:] = [1, 2, 0xffffffff, 4]
                cpu.gpio_in, cpu.z_flag = pins, 1-z
                cpu.instruction_memory[:2] = [0x3448, 0x7407]
                cpu.step()
                self.assertEqual(cpu.registers, [1, 2, value, 4])
                self.assertEqual((cpu.pc, cpu.z_flag), (1, z))
                cpu.step()
                self.assertEqual(cpu.pc, target)

    def test_host_does_not_change_z(self):
        # Depth one, IN R0, 1 then PULL/PUSH via R3 and HALT.
        for pins, data, z in ((0, 0x80000001, 1), (1, 0, 0)):
            with self.subTest(pins=pins):
                engine = Engine(1)
                engine.clock(Drive(reset=1, run=0))
                for word in (0x3002, 0x8600, 0x8e00, 0x0200):
                    engine.clock(Drive(run=0, load_valid=1, load_data=word,
                                       load_last=int(word == 0x0200)))
                sample = engine.clock(Drive(pins=pins, tx_valid=1, tx_data=data))
                pull = engine.clock(Drive())
                push = engine.clock(Drive())
                halt = engine.clock(Drive(rx_ready=1))
                self.assertEqual((sample.tx_ready, pull.r3, push.rx_level), (1, data, 1))
                self.assertEqual((halt.rx_valid, halt.rx_data, halt.halted), (1, data, 1))
                self.assertEqual([r.z for r in (sample, pull, push, halt)], [z]*4)
