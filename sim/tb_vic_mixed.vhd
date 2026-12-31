-- The 6569 mixes addresses at the character ROM. The cartridge must still
-- see the original bus address because it can change EXROM in response.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity tb_vic_mixed is end;

architecture test of tb_vic_mixed is
    signal clk, cpu, mix, kbb, forceMode, exrom, ultimax : std_logic := '0';
    signal aec, rst : std_logic := '1';
    signal romH, prefRomH, ram : std_logic;
    signal vic, busAddr : unsigned(15 downto 0) := (others => '0');
    signal data : unsigned(7 downto 0);
begin
    -- Kingsoft Business Basic (54), GAME low, ROM enabled, reads only.
    forceMode <= '1' when kbb = '1' and busAddr(15 downto 13) = "111" else '0';
    exrom <= forceMode or ultimax;

    dut: entity work.fpga64_buslogic port map (
        clk => clk, reset => rst, bios => "01", cpuHasBus => cpu, aec => aec,
        ramData => x"A5", bankSwitch => "111", game => '0', exrom => exrom,
        io_rom => '0', io_ext => '0', io_data => x"00", io_enable => '1',
        c64rom_addr => (others => '0'), c64rom_data => x"00", c64rom_wr => '0',
        cpuWe => '0', cpuAddr => x"E234", cpuData => x"00", vicAddr => vic,
        vicAddrFrom => to_unsigned(16#2023#, 14), vicAddrTo => to_unsigned(16#11FA#, 14),
        vicFetchMix => mix, vicData => x"00", sidData => x"00", colorData => x"0",
        cia1Data => x"00", cia2Data => x"00", lastVicData => x"00",
        systemAddr => busAddr, dataToVic => data, cs_UMAXromH => romH, cs_ram => ram,
        pref_addr => x"F024", pref_is_cpu => '0', pref_UMAXromH => prefRomH
    );

    process
        procedure tick is
        begin
            wait for 1 ns;
            clk <= '1';
            wait for 1 ns;
            clk <= '0';
            wait for 1 ns;
        end;
    begin
        tick;
        rst <= '0';
        vic <= x"2023";
        mix <= '1';
        tick;
        assert data = x"D2" and ram = '0' report "wrong mixed ROM byte at $1123" severity failure;
        assert busAddr = x"2023" report "mixed address leaked onto cartridge bus" severity failure;

        ultimax <= '1';
        tick;
        assert data = x"A5" and ram = '1' and busAddr = x"2023" and prefRomH = '1'
            report "Ultimax decode or prefetch" severity failure;
        ultimax <= '0';
        vic <= x"6023";
        tick;
        assert data = x"A5" and ram = '1' report "character ROM in bank 1" severity failure;
        vic <= x"A023";
        tick;
        assert data = x"D2" and busAddr = x"A023" report "mixed fetch in bank 2" severity failure;
        mix <= '0';
        tick;
        assert data = x"A5" and ram = '1' report "ordinary RAM" severity failure;
        vic <= x"1000";
        tick;
        assert data = x"C1" report "ordinary character ROM" severity failure;

        -- Sweep all addresses with the mixed-fetch inputs held active.
        kbb <= '1';
        mix <= '1';
        for i in 0 to 65535 loop
            vic <= to_unsigned(i, 16);
            wait for 1 ns;
            assert busAddr = to_unsigned(i, 16) report "unstable system address" severity failure;
            assert (forceMode = '1') = (i >= 16#E000#) and prefRomH = forceMode
                report "wrong cartridge mode or prefetch" severity failure;
            assert (romH = '1') = (i >= 16#F000#) report "wrong VIC ROMH" severity failure;
        end loop;

        vic <= x"2023";
        cpu <= '1';
        tick;
        assert busAddr = x"E234" and forceMode = '1' report "CPU ownership" severity failure;
        cpu <= '0';
        aec <= '0';
        tick;
        assert busAddr = x"E234" and forceMode = '1' report "AEC" severity failure;
        aec <= '1';
        tick;
        assert busAddr = x"2023" and forceMode = '0' and data = x"D2"
            report "cartridge did not release Ultimax" severity failure;
        report "PASS mixed fetch, bank selection, CPU, AEC, cartridge decode and prefetch";
        wait;
    end process;
end;
