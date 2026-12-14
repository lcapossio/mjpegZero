-- SPDX-License-Identifier: Apache-2.0
-- Copyright (c) 2026 Leonardo Capossio - bard0 design

-- ============================================================================
-- 1D 8-point Forward DCT (Scaled Fixed-Point) - VHDL mirror of rtl/dct_1d.v
-- ============================================================================
-- Matrix-multiply DCT with even/odd decomposition:
--   C[k] = sum_{n=0}^{7} x[n] * c[k][n]
-- Every row of the 13-bit cosine table is exactly symmetric (k even) or
-- antisymmetric (k odd) about its centre, c[k][7-n] = (-1)^k * c[k][n], so
--   C[k] = sum_{n=0}^{3} c[k][n] * (x[n] + (-1)^k * x[7-n])
-- is an integer identity: 4 multiplies per coefficient instead of 8, with
-- results bit-identical to the full 8-tap product.
--
-- Pipeline: one 8-sample row per 8 clocks in, one row per 8 clocks out;
-- 4 clocks from the row snapshot to its first output.
--
-- DSP48E1 mapping: x[n] / x[7-n] snapshots -> D / A registers, the +/- is the
-- pre-adder (ADREG, chosen per cycle by k parity), coefficient -> B register,
-- product -> MREG. Keep that structure (no reset or clock enable on the
-- pre-add, coefficient and product registers, a dedicated parity register)
-- or synthesis falls back to fabric adders and duplicates the snapshot.
-- ============================================================================

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity dct_1d is
    port (
        clk       : in  std_logic;
        rst_n     : in  std_logic;

        in_valid  : in  std_logic;
        in_data   : in  std_logic_vector(11 downto 0);
        in_last   : in  std_logic;   -- unused: row boundary tracked by in_cnt

        out_valid : out std_logic;
        out_data  : out std_logic_vector(15 downto 0);
        out_last  : out std_logic
    );
end entity dct_1d;

architecture rtl of dct_1d is

    type sample_array_t is array (0 to 7) of signed(11 downto 0);
    type half_array_t   is array (0 to 3) of signed(11 downto 0);
    type coeff_array_t  is array (0 to 63) of signed(12 downto 0);
    type ad_array_t     is array (0 to 3) of signed(12 downto 0);
    type prod_array_t   is array (0 to 3) of signed(25 downto 0);

    -- Only columns 0..3 are read (the even/odd identity supplies 4..7); the
    -- full table is kept so the symmetry is visible.
    constant COS_ROM : coeff_array_t := (
         0 => to_signed(1448, 13),  1 => to_signed(1448, 13),  2 => to_signed(1448, 13),  3 => to_signed(1448, 13),
         4 => to_signed(1448, 13),  5 => to_signed(1448, 13),  6 => to_signed(1448, 13),  7 => to_signed(1448, 13),
         8 => to_signed(2009, 13),  9 => to_signed(1703, 13), 10 => to_signed(1138, 13), 11 => to_signed(400, 13),
        12 => to_signed(-400, 13), 13 => to_signed(-1138, 13),14 => to_signed(-1703, 13),15 => to_signed(-2009, 13),
        16 => to_signed(1892, 13), 17 => to_signed(784, 13),  18 => to_signed(-784, 13), 19 => to_signed(-1892, 13),
        20 => to_signed(-1892, 13),21 => to_signed(-784, 13), 22 => to_signed(784, 13),  23 => to_signed(1892, 13),
        24 => to_signed(1703, 13), 25 => to_signed(-400, 13), 26 => to_signed(-2009, 13),27 => to_signed(-1138, 13),
        28 => to_signed(1138, 13), 29 => to_signed(2009, 13), 30 => to_signed(400, 13),  31 => to_signed(-1703, 13),
        32 => to_signed(1448, 13), 33 => to_signed(-1448, 13),34 => to_signed(-1448, 13),35 => to_signed(1448, 13),
        36 => to_signed(1448, 13), 37 => to_signed(-1448, 13),38 => to_signed(-1448, 13),39 => to_signed(1448, 13),
        40 => to_signed(1138, 13), 41 => to_signed(-2009, 13),42 => to_signed(400, 13),  43 => to_signed(1703, 13),
        44 => to_signed(-1703, 13),45 => to_signed(-400, 13), 46 => to_signed(2009, 13), 47 => to_signed(-1138, 13),
        48 => to_signed(784, 13),  49 => to_signed(-1892, 13),50 => to_signed(1892, 13), 51 => to_signed(-784, 13),
        52 => to_signed(-784, 13), 53 => to_signed(1892, 13), 54 => to_signed(-1892, 13),55 => to_signed(784, 13),
        56 => to_signed(400, 13),  57 => to_signed(-1138, 13),58 => to_signed(1703, 13), 59 => to_signed(-2009, 13),
        60 => to_signed(2009, 13), 61 => to_signed(-1703, 13),62 => to_signed(1138, 13), 63 => to_signed(-400, 13)
    );

    signal x      : sample_array_t := (others => (others => '0'));
    signal d_snap : half_array_t   := (others => (others => '0'));   -- x[n]
    signal a_snap : half_array_t   := (others => (others => '0'));   -- x[7-n]

    signal in_cnt       : unsigned(2 downto 0) := (others => '0');
    signal in_row_ready : std_logic := '0';

    signal calc_k      : unsigned(2 downto 0) := (others => '0');
    signal calc_active : std_logic := '0';
    signal sub_r       : std_logic := '0';   -- k parity, drives the pre-adder +/-

    signal ad     : ad_array_t   := (others => (others => '0'));
    signal coef   : ad_array_t   := (others => (others => '0'));
    signal prod   : prod_array_t := (others => (others => '0'));
    signal sum_01 : signed(26 downto 0) := (others => '0');
    signal sum_23 : signed(26 downto 0) := (others => '0');

    signal p1_valid, p2_valid, p3_valid : std_logic := '0';
    signal p1_last,  p2_last,  p3_last  : std_logic := '0';

    signal out_valid_r : std_logic := '0';
    signal out_data_r  : std_logic_vector(15 downto 0) := (others => '0');
    signal out_last_r  : std_logic := '0';

begin

    out_valid <= out_valid_r;
    out_data  <= out_data_r;
    out_last  <= out_last_r;

    -- Input collection: gather 8 samples
    process (clk)
    begin
        if rising_edge(clk) then
            if rst_n = '0' then
                in_cnt <= (others => '0');
                in_row_ready <= '0';
            else
                in_row_ready <= '0';
                if in_valid = '1' then
                    x(to_integer(in_cnt)) <= signed(in_data);
                    if in_cnt = 7 then
                        in_cnt <= (others => '0');
                        in_row_ready <= '1';
                    else
                        in_cnt <= in_cnt + 1;
                    end if;
                end if;
            end if;
        end if;
    end process;

    -- Snapshot the butterfly operands so the next row can arrive back-to-back
    process (clk)
    begin
        if rising_edge(clk) then
            if in_row_ready = '1' then
                for m in 0 to 3 loop
                    d_snap(m) <= x(m);
                    a_snap(m) <= x(7 - m);
                end loop;
            end if;
        end if;
    end process;

    -- Output coefficient sequencer: k = 0..7, one per clock after a snapshot
    process (clk)
    begin
        if rising_edge(clk) then
            if rst_n = '0' then
                calc_k <= (others => '0');
                calc_active <= '0';
            else
                if in_row_ready = '1' then
                    calc_k <= (others => '0');
                    calc_active <= '1';
                elsif calc_active = '1' then
                    if calc_k = 7 then
                        calc_active <= '0';
                    else
                        calc_k <= calc_k + 1;
                    end if;
                end if;
            end if;
        end if;
    end process;

    process (clk)
    begin
        if rising_edge(clk) then
            if rst_n = '0' then
                sub_r <= '0';
            elsif in_row_ready = '1' then
                sub_r <= '0';
            elsif calc_active = '1' then
                sub_r <= not sub_r;
            end if;
        end if;
    end process;

    -- Datapath
    --   stage 1: ad[n]   = x[n] +/- x[7-n]   (13 bits), coef[n] = c[k][n]
    --   stage 2: prod[n] = ad[n] * coef[n]   (26 bits)
    --   stage 3: pairwise sums               (27 bits)
    --   output : (sum + 2^11) >> 12, rounded, low 16 bits
    process (clk)
    begin
        if rising_edge(clk) then
            for n in 0 to 3 loop
                coef(n) <= COS_ROM(to_integer(calc_k) * 8 + n);
                if sub_r = '1' then
                    ad(n) <= resize(d_snap(n), 13) - resize(a_snap(n), 13);
                else
                    ad(n) <= resize(d_snap(n), 13) + resize(a_snap(n), 13);
                end if;
                prod(n) <= ad(n) * coef(n);
            end loop;
            if p2_valid = '1' then
                sum_01 <= resize(prod(0), 27) + resize(prod(1), 27);
                sum_23 <= resize(prod(2), 27) + resize(prod(3), 27);
            end if;
        end if;
    end process;

    process (clk)
        variable final_sum : signed(27 downto 0);
        variable shifted   : signed(27 downto 0);
    begin
        if rising_edge(clk) then
            if rst_n = '0' then
                p1_valid <= '0';
                p2_valid <= '0';
                p3_valid <= '0';
                p1_last  <= '0';
                p2_last  <= '0';
                p3_last  <= '0';
                out_valid_r <= '0';
                out_last_r  <= '0';
                out_data_r  <= (others => '0');
            else
                p1_valid <= calc_active;
                if calc_active = '1' and calc_k = 7 then
                    p1_last <= '1';
                else
                    p1_last <= '0';
                end if;
                p2_valid <= p1_valid;
                p2_last  <= p1_last;
                p3_valid <= p2_valid;
                p3_last  <= p2_last;
                out_valid_r <= p3_valid;
                out_last_r  <= p3_last;
                if p3_valid = '1' then
                    final_sum := resize(sum_01, 28) + resize(sum_23, 28) + to_signed(2048, 28);
                    shifted := shift_right(final_sum, 12);
                    out_data_r <= std_logic_vector(shifted(15 downto 0));  -- intentional 28->16 truncation
                end if;
            end if;
        end if;
    end process;

end architecture rtl;
