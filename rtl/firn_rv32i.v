// firn_rv32i: a small RV32I core, machine mode only.
//
// Three-stage pipeline, built around synchronous (block) RAMs:
//
//   IF  The core drives imem_addr; the instruction memory returns the word on
//       imem_rdata in the next cycle. The memory's output register is the
//       IF/ID pipeline register.
//   ID  The instruction on imem_rdata addresses the register file, which is
//       also a synchronous RAM: its rs1/rs2 values appear in the next cycle,
//       when the instruction has moved to EX.
//   EX  Decode, ALU, branch resolution, load/store, register write-back.
//
// Hazards
//   * Register read-after-write: the register file is read at the same clock
//     edge at which the instruction in EX writes back, so the RAM returns the
//     old value. The written value is captured in a forwarding register at
//     that edge and selected in EX instead. Older writes are already in the
//     RAM, so no other bypass is needed.
//   * Control: IF fetches sequentially. A taken branch or jump in EX sends its
//     target straight to imem_addr and turns the wrong-path instruction in ID
//     into a bubble: one cycle of penalty. FENCE.I does the same with pc+4,
//     so the instruction after it is fetched after all earlier stores.
//   * Loads: data memory is synchronous, so a load stays in EX for a second
//     cycle (state LOAD) and writes back from dmem_rdata. ID holds, and
//     re-reads the register file (with forwarding) at the end of that cycle.
//
// There is no Zicsr and no trap vector. Any exception (illegal instruction,
// misaligned load, store or jump target) and ECALL/EBREAK stop the core: it
// enters state HALT, raises `halted` and reports an mcause-style code on
// `halt_cause`.
//
// When FIRN_RVFI is defined the core also drives the RISC-V Formal Interface
// (RVFI, one retirement channel) for YosysHQ riscv-formal.

`default_nettype none

module firn_rv32i #(
    parameter [31:0] RESET_ADDR = 32'h0000_0000
) (
    input  wire        clk,
    input  wire        rst,         // synchronous, active high

    // Instruction memory, synchronous read: imem_rdata = mem[imem_addr] one
    // cycle after imem_addr is presented.
    output wire [31:0] imem_addr,
    input  wire [31:0] imem_rdata,

    // Data memory, synchronous read and byte-enable write at the clock edge.
    output wire        dmem_re,
    output wire [3:0]  dmem_we,
    output wire [31:0] dmem_addr,   // word aligned
    output wire [31:0] dmem_wdata,  // byte lanes already in position
    input  wire [31:0] dmem_rdata,

    output wire        halted,
    output wire [3:0]  halt_cause   // 0 jump target misaligned, 2 illegal,
                                    // 3 EBREAK, 4 load misaligned,
                                    // 6 store misaligned, 11 ECALL
`ifdef FIRN_RVFI
    ,
    output reg         rvfi_valid,
    output reg  [63:0] rvfi_order,
    output reg  [31:0] rvfi_insn,
    output reg         rvfi_trap,
    output reg         rvfi_halt,
    output reg         rvfi_intr,
    output reg  [1:0]  rvfi_mode,
    output reg  [1:0]  rvfi_ixl,
    output reg  [4:0]  rvfi_rs1_addr,
    output reg  [4:0]  rvfi_rs2_addr,
    output reg  [31:0] rvfi_rs1_rdata,
    output reg  [31:0] rvfi_rs2_rdata,
    output reg  [4:0]  rvfi_rd_addr,
    output reg  [31:0] rvfi_rd_wdata,
    output reg  [31:0] rvfi_pc_rdata,
    output reg  [31:0] rvfi_pc_wdata,
    output reg  [31:0] rvfi_mem_addr,
    output reg  [3:0]  rvfi_mem_rmask,
    output reg  [3:0]  rvfi_mem_wmask,
    output reg  [31:0] rvfi_mem_rdata,
    output reg  [31:0] rvfi_mem_wdata
`endif
);

    localparam [1:0] S_RUN  = 2'd0;  // EX executes (or holds a bubble)
    localparam [1:0] S_LOAD = 2'd1;  // second EX cycle of a load
    localparam [1:0] S_HALT = 2'd2;

    reg [1:0] state;
    reg [3:0] halt_cause_q;

    // ------------------------------------------------------------------
    // ID: the instruction on imem_rdata, fetched from id_pc
    // ------------------------------------------------------------------
    reg  [31:0] id_pc;
    wire [31:0] id_pc_plus4 = id_pc + 32'd4;
    wire [4:0]  id_rs1      = imem_rdata[19:15];
    wire [4:0]  id_rs2      = imem_rdata[24:20];

    // ------------------------------------------------------------------
    // EX: pipeline register and decode
    // ------------------------------------------------------------------
    reg         ex_valid;
    reg  [31:0] ex_insn;
    reg  [31:0] ex_pc;

    wire [6:0]  opcode = ex_insn[6:0];
    wire [4:0]  rd     = ex_insn[11:7];
    wire [2:0]  funct3 = ex_insn[14:12];
    wire [4:0]  rs1    = ex_insn[19:15];
    wire [4:0]  rs2    = ex_insn[24:20];
    wire [6:0]  funct7 = ex_insn[31:25];

    wire [31:0] imm_i = {{20{ex_insn[31]}}, ex_insn[31:20]};
    wire [31:0] imm_s = {{20{ex_insn[31]}}, ex_insn[31:25], ex_insn[11:7]};
    wire [31:0] imm_b = {{19{ex_insn[31]}}, ex_insn[31], ex_insn[7], ex_insn[30:25], ex_insn[11:8], 1'b0};
    wire [31:0] imm_u = {ex_insn[31:12], 12'b0};
    wire [31:0] imm_j = {{11{ex_insn[31]}}, ex_insn[31], ex_insn[19:12], ex_insn[20], ex_insn[30:21], 1'b0};

    wire op_lui    = opcode == 7'b0110111;
    wire op_auipc  = opcode == 7'b0010111;
    wire op_jal    = opcode == 7'b1101111;
    wire op_jalr   = opcode == 7'b1100111;
    wire op_branch = opcode == 7'b1100011;
    wire op_load   = opcode == 7'b0000011;
    wire op_store  = opcode == 7'b0100011;
    wire op_imm    = opcode == 7'b0010011;
    wire op_reg    = opcode == 7'b0110011;
    wire op_fence  = opcode == 7'b0001111;
    wire is_fencei = op_fence && funct3 == 3'b001;
    wire is_ecall  = ex_insn == 32'h0000_0073;
    wire is_ebreak = ex_insn == 32'h0010_0073;

    // Exactly the RV32I encodings (plus FENCE.I) are legal. FENCE and
    // FENCE.I ignore their reserved fields, as the spec requires.
    wire shift_imm = op_imm && funct3[1:0] == 2'b01;     // SLLI, SRLI, SRAI
    wire legal =
          op_lui | op_auipc | op_jal
        | (op_jalr   && funct3 == 3'b000)
        | (op_branch && funct3[2:1] != 2'b01)
        | (op_load   && funct3 != 3'b011 && funct3[2:1] != 2'b11)
        | (op_store  && !funct3[2] && funct3 != 3'b011)
        | (op_imm    && (!shift_imm || funct7 == 7'b0000000
                         || (funct3[2] && funct7 == 7'b0100000)))
        | (op_reg    && (funct7 == 7'b0000000
                         || (funct7 == 7'b0100000 && (funct3 == 3'b000 || funct3 == 3'b101))))
        | (op_fence  && funct3[2:1] == 2'b00)
        | is_ecall | is_ebreak;

    // ------------------------------------------------------------------
    // Register file: 32 x 32-bit synchronous RAM (block RAM on FPGAs),
    // read with the ID instruction's register numbers, written from EX.
    // x0 is never written and reads as zero.
    // ------------------------------------------------------------------
    wire        wb_we;
    wire [31:0] wb_val;

    (* ram_style = "block" *) reg [31:0] regs [0:31];
    reg  [31:0] rf_rdata1, rf_rdata2;
    always @(posedge clk) begin
        if (wb_we)
            regs[rd] <= wb_val;
        rf_rdata1 <= regs[id_rs1];
        rf_rdata2 <= regs[id_rs2];
    end

    // Bypass for the write that happens at the same edge as the read.
    reg        fwd1, fwd2;
    reg [31:0] fwd_val;
    always @(posedge clk) begin
        fwd1    <= wb_we && rd == id_rs1;
        fwd2    <= wb_we && rd == id_rs2;
        fwd_val <= wb_val;
    end

    wire [31:0] rs1_val = (rs1 == 5'd0) ? 32'd0 : fwd1 ? fwd_val : rf_rdata1;
    wire [31:0] rs2_val = (rs2 == 5'd0) ? 32'd0 : fwd2 ? fwd_val : rf_rdata2;

    // ------------------------------------------------------------------
    // ALU and branch compare
    // ------------------------------------------------------------------
    wire [31:0] alu_b   = op_imm ? imm_i : rs2_val;
    wire [4:0]  shamt   = alu_b[4:0];
    wire [32:0] diff    = {1'b0, rs1_val} - {1'b0, alu_b};
    wire        lt_u    = diff[32];
    wire        lt_s    = (rs1_val[31] != alu_b[31]) ? rs1_val[31] : diff[31];
    wire        eq      = rs1_val == alu_b;
    wire [31:0] sra_res = $signed(rs1_val) >>> shamt;

    reg [31:0] alu_res;
    always @* begin
        case (funct3)
            3'b000:  alu_res = (op_reg && funct7[5]) ? diff[31:0] : rs1_val + alu_b;
            3'b001:  alu_res = rs1_val << shamt;
            3'b010:  alu_res = {31'd0, lt_s};
            3'b011:  alu_res = {31'd0, lt_u};
            3'b100:  alu_res = rs1_val ^ alu_b;
            3'b101:  alu_res = funct7[5] ? sra_res : rs1_val >> shamt;
            3'b110:  alu_res = rs1_val | alu_b;
            default: alu_res = rs1_val & alu_b;
        endcase
    end

    reg br_taken;
    always @* begin
        case (funct3)
            3'b000:  br_taken = eq;
            3'b001:  br_taken = !eq;
            3'b100:  br_taken = lt_s;
            3'b101:  br_taken = !lt_s;
            3'b110:  br_taken = lt_u;
            3'b111:  br_taken = !lt_u;
            default: br_taken = 1'b0;
        endcase
    end

    // ------------------------------------------------------------------
    // Jump targets, load/store address
    // ------------------------------------------------------------------
    // FENCE.I "jumps" to the next instruction: the word already fetched into
    // ID may predate a store that is still in EX, so it is fetched again.
    wire [31:0] pc_plus4 = ex_pc + 32'd4;
    wire [31:0] pc_rel   = ex_pc + (op_jal ? imm_j : op_auipc ? imm_u : is_fencei ? 32'd4 : imm_b);
    wire [31:0] addr_sum = rs1_val + (op_store ? imm_s : imm_i);  // JALR, loads, stores

    wire        jump      = op_jal || op_jalr || (op_branch && br_taken) || is_fencei;
    wire [31:0] jump_dest = op_jalr ? {addr_sum[31:1], 1'b0} : pc_rel;

    // ------------------------------------------------------------------
    // Exceptions
    // ------------------------------------------------------------------
    wire [1:0] ls_off      = addr_sum[1:0];
    wire       ls_misal    = (funct3[1:0] == 2'b01 && ls_off[0]) ||
                             (funct3[1:0] == 2'b10 && ls_off != 2'b00);
    wire       jump_misal  = jump && jump_dest[1];
    wire       load_misal  = op_load && ls_misal;
    wire       store_misal = op_store && ls_misal;
    wire       exception   = !legal || is_ecall || is_ebreak || jump_misal || load_misal || store_misal;

    reg [3:0] cause;
    always @* begin
        if (!legal)           cause = 4'd2;
        else if (jump_misal)  cause = 4'd0;
        else if (load_misal)  cause = 4'd4;
        else if (store_misal) cause = 4'd6;
        else if (is_ebreak)   cause = 4'd3;
        else                  cause = 4'd11;
    end

    // ------------------------------------------------------------------
    // Pipeline control
    // ------------------------------------------------------------------
    // Nothing commits while rst is high: no register write, no load or
    // store, no RVFI report (formal/memcheck.sv, task "reset").
    wire ex_run   = !rst && state == S_RUN && ex_valid;
    wire in_load  = !rst && state == S_LOAD;
    wire trap     = ex_run && exception;
    wire ok       = ex_run && !exception;
    wire do_ld    = ok && op_load;                 // first cycle of a load: ID holds
    wire do_st    = ok && op_store;
    wire redirect = ok && jump;
    wire advance  = (state == S_RUN && !trap && !do_ld) || in_load;  // ID -> EX

    assign imem_addr = rst      ? RESET_ADDR :
                       redirect ? jump_dest  :
                       advance  ? id_pc_plus4 : id_pc;

    always @(posedge clk) begin
        if (rst) begin
            state        <= S_RUN;
            id_pc        <= RESET_ADDR;
            ex_valid     <= 1'b0;
            halt_cause_q <= 4'd0;
        end else begin
            if (trap) begin
                state        <= S_HALT;
                halt_cause_q <= cause;
            end else if (do_ld) begin
                state <= S_LOAD;
            end else if (in_load) begin
                state <= S_RUN;
            end
            if (advance) begin
                ex_valid <= !redirect;
                ex_insn  <= imem_rdata;
                ex_pc    <= id_pc;
                id_pc    <= redirect ? jump_dest : id_pc_plus4;
            end
        end
    end

    // ------------------------------------------------------------------
    // Memory interface
    // ------------------------------------------------------------------
    reg [3:0] byte_mask;
    always @* begin
        case (funct3[1:0])
            2'b00:   byte_mask = 4'b0001 << ls_off;
            2'b01:   byte_mask = 4'b0011 << ls_off;
            default: byte_mask = 4'b1111;
        endcase
    end

    reg [31:0] store_data;
    always @* begin
        case (funct3[1:0])
            2'b00:   store_data = {4{rs2_val[7:0]}};
            2'b01:   store_data = {2{rs2_val[15:0]}};
            default: store_data = rs2_val;
        endcase
    end

    assign dmem_re    = do_ld;
    assign dmem_we    = do_st ? byte_mask : 4'b0000;
    assign dmem_addr  = {addr_sum[31:2], 2'b00};
    assign dmem_wdata = store_data;

    // ------------------------------------------------------------------
    // Write-back: from EX, or from dmem_rdata in the LOAD cycle (the load
    // is still in EX then, so rd and funct3 come from ex_insn).
    // ------------------------------------------------------------------
    reg [1:0] ld_off;
    always @(posedge clk) begin
        if (do_ld) ld_off <= ls_off;
    end

    wire [31:0] ld_shifted = dmem_rdata >> {ld_off, 3'b000};
    reg  [31:0] ld_value;
    always @* begin
        case (funct3)
            3'b000:  ld_value = {{24{ld_shifted[7]}}, ld_shifted[7:0]};    // LB
            3'b001:  ld_value = {{16{ld_shifted[15]}}, ld_shifted[15:0]};  // LH
            3'b100:  ld_value = {24'd0, ld_shifted[7:0]};                  // LBU
            3'b101:  ld_value = {16'd0, ld_shifted[15:0]};                 // LHU
            default: ld_value = ld_shifted;                                // LW
        endcase
    end

    wire writes_rd = op_lui || op_auipc || op_jal || op_jalr || op_imm || op_reg;

    reg [31:0] ex_result;
    always @* begin
        if (op_lui)                 ex_result = imm_u;
        else if (op_auipc)          ex_result = pc_rel;
        else if (op_jal || op_jalr) ex_result = pc_plus4;
        else                        ex_result = alu_res;
    end

    assign wb_we  = rd != 5'd0 && (in_load || (ok && writes_rd));
    assign wb_val = in_load ? ld_value : ex_result;

    assign halted     = state == S_HALT;
    assign halt_cause = halt_cause_q;

`ifdef FIRN_RVFI
    // ------------------------------------------------------------------
    // RVFI: an instruction is reported in the cycle after it retires.
    // Loads retire at the end of the LOAD cycle, everything else in EX.
    // ------------------------------------------------------------------
    wire uses_rs1 = op_jalr || op_branch || op_load || op_store || op_imm || op_reg;
    wire uses_rs2 = op_branch || op_store || op_reg;

    reg [63:0] insn_count;
    reg [31:0] ld_rs1_val;
    reg [31:0] ld_addr;
    reg [3:0]  ld_rmask;

    always @(posedge clk) begin
        if (do_ld) begin
            ld_rs1_val <= rs1_val;
            ld_addr    <= dmem_addr;
            ld_rmask   <= byte_mask;
        end
    end

    always @(posedge clk) begin
        if (rst) begin
            rvfi_valid <= 1'b0;
            insn_count <= 64'd0;
        end else if (trap || (ok && !op_load) || in_load) begin
            rvfi_valid     <= 1'b1;
            rvfi_order     <= insn_count;
            insn_count     <= insn_count + 64'd1;
            rvfi_insn      <= ex_insn;
            rvfi_trap      <= trap;
            rvfi_halt      <= trap;
            rvfi_intr      <= 1'b0;
            rvfi_mode      <= 2'd3;
            rvfi_ixl       <= 2'd1;
            rvfi_rs1_addr  <= uses_rs1 ? rs1 : 5'd0;
            rvfi_rs2_addr  <= uses_rs2 ? rs2 : 5'd0;
            rvfi_rs1_rdata <= !uses_rs1 ? 32'd0 : in_load ? ld_rs1_val : rs1_val;
            rvfi_rs2_rdata <= uses_rs2 ? rs2_val : 32'd0;
            rvfi_rd_addr   <= (!trap && (writes_rd || in_load)) ? rd : 5'd0;
            rvfi_rd_wdata  <= wb_we ? wb_val : 32'd0;
            rvfi_pc_rdata  <= ex_pc;
            rvfi_pc_wdata  <= trap ? ex_pc : redirect ? jump_dest : pc_plus4;
            rvfi_mem_addr  <= in_load ? ld_addr : do_st ? dmem_addr : 32'd0;
            rvfi_mem_rmask <= in_load ? ld_rmask : 4'b0000;
            rvfi_mem_wmask <= dmem_we;
            rvfi_mem_rdata <= in_load ? dmem_rdata : 32'd0;
            rvfi_mem_wdata <= do_st ? dmem_wdata : 32'd0;
        end else begin
            rvfi_valid <= 1'b0;
        end
    end
`endif

endmodule

`default_nettype wire
