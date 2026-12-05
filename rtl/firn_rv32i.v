// firn_rv32i: a small RV32I core, machine mode only.
//
// Micro-architecture
//   * One instruction executes per cycle (state EXEC). Instruction memory is
//     synchronous: the core drives imem_addr with the address of the NEXT
//     instruction, and the memory returns it on imem_rdata in the next cycle.
//     The memory's output register is the fetch stage, so this is a two-stage
//     fetch/execute design with no fetch buffer.
//   * Branches and jumps resolve in EXEC and feed the next fetch address
//     directly, so there are no control hazards and no branch penalty.
//   * Data memory is synchronous too. A load spends one extra cycle (state
//     LOAD) waiting for dmem_rdata and writes the register file from it.
//     Nothing else executes during that cycle, so there is no load-use hazard.
//   * There is no Zicsr and no trap vector. Any exception (illegal
//     instruction, misaligned load/store/jump target) and ECALL/EBREAK stop the
//     core: it enters state HALT, raises `halted`, and reports an mcause-style
//     code on `halt_cause`.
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

    localparam [1:0] S_EXEC = 2'd0;
    localparam [1:0] S_LOAD = 2'd1;
    localparam [1:0] S_HALT = 2'd2;

    reg [1:0]  state;
    reg [31:0] pc;
    reg [3:0]  halt_cause_q;

    // ------------------------------------------------------------------
    // Decode
    // ------------------------------------------------------------------
    wire [31:0] insn   = imem_rdata;
    wire [6:0]  opcode = insn[6:0];
    wire [4:0]  rd     = insn[11:7];
    wire [2:0]  funct3 = insn[14:12];
    wire [4:0]  rs1    = insn[19:15];
    wire [4:0]  rs2    = insn[24:20];
    wire [6:0]  funct7 = insn[31:25];

    wire [31:0] imm_i = {{20{insn[31]}}, insn[31:20]};
    wire [31:0] imm_s = {{20{insn[31]}}, insn[31:25], insn[11:7]};
    wire [31:0] imm_b = {{19{insn[31]}}, insn[31], insn[7], insn[30:25], insn[11:8], 1'b0};
    wire [31:0] imm_u = {insn[31:12], 12'b0};
    wire [31:0] imm_j = {{11{insn[31]}}, insn[31], insn[19:12], insn[20], insn[30:21], 1'b0};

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
    wire is_ecall  = insn == 32'h0000_0073;
    wire is_ebreak = insn == 32'h0010_0073;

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
    // Register file: 31 x 32-bit, x0 reads as zero
    // ------------------------------------------------------------------
    reg  [31:0] regs [0:31];
    wire [31:0] rs1_val = (rs1 == 5'd0) ? 32'd0 : regs[rs1];
    wire [31:0] rs2_val = (rs2 == 5'd0) ? 32'd0 : regs[rs2];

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
    // Next PC, load/store address
    // ------------------------------------------------------------------
    wire [31:0] pc_plus4 = pc + 32'd4;
    wire [31:0] pc_rel   = pc + (op_jal ? imm_j : op_auipc ? imm_u : imm_b);
    wire [31:0] addr_sum = rs1_val + (op_store ? imm_s : imm_i);  // JALR, loads, stores

    wire        jump      = op_jal || op_jalr || (op_branch && br_taken);
    wire [31:0] jump_dest = op_jalr ? {addr_sum[31:1], 1'b0} : pc_rel;
    wire [31:0] next_pc   = jump ? jump_dest : pc_plus4;

    // ------------------------------------------------------------------
    // Exceptions
    // ------------------------------------------------------------------
    wire [1:0] ls_off   = addr_sum[1:0];
    wire       ls_misal = (funct3[1:0] == 2'b01 && ls_off[0]) ||
                          (funct3[1:0] == 2'b10 && ls_off != 2'b00);
    wire       jump_misal  = jump && jump_dest[1];
    wire       load_misal  = op_load && ls_misal;
    wire       store_misal = op_store && ls_misal;
    wire       trap = !legal || is_ecall || is_ebreak || jump_misal || load_misal || store_misal;

    reg [3:0] cause;
    always @* begin
        if (!legal)           cause = 4'd2;
        else if (jump_misal)  cause = 4'd0;
        else if (load_misal)  cause = 4'd4;
        else if (store_misal) cause = 4'd6;
        else if (is_ebreak)   cause = 4'd3;
        else                  cause = 4'd11;
    end

    wire exec  = state == S_EXEC;
    wire do_ld = exec && op_load && !trap;
    wire do_st = exec && op_store && !trap;

    // ------------------------------------------------------------------
    // Memory interfaces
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

    assign imem_addr  = rst ? RESET_ADDR : (exec && !trap && !op_load) ? next_pc : pc;
    assign dmem_re    = do_ld;
    assign dmem_we    = do_st ? byte_mask : 4'b0000;
    assign dmem_addr  = {addr_sum[31:2], 2'b00};
    assign dmem_wdata = store_data;

    // ------------------------------------------------------------------
    // Load completion (state LOAD)
    // ------------------------------------------------------------------
    reg [4:0] ld_rd;
    reg [2:0] ld_funct3;
    reg [1:0] ld_off;

    wire [31:0] ld_shifted = dmem_rdata >> {ld_off, 3'b000};
    reg  [31:0] ld_value;
    always @* begin
        case (ld_funct3)
            3'b000:  ld_value = {{24{ld_shifted[7]}}, ld_shifted[7:0]};    // LB
            3'b001:  ld_value = {{16{ld_shifted[15]}}, ld_shifted[15:0]};  // LH
            3'b100:  ld_value = {24'd0, ld_shifted[7:0]};                  // LBU
            3'b101:  ld_value = {16'd0, ld_shifted[15:0]};                 // LHU
            default: ld_value = ld_shifted;                                // LW
        endcase
    end

    // ------------------------------------------------------------------
    // Register write-back
    // ------------------------------------------------------------------
    wire writes_rd = op_lui || op_auipc || op_jal || op_jalr || op_imm || op_reg;

    reg [31:0] ex_result;
    always @* begin
        if (op_lui)                 ex_result = imm_u;
        else if (op_auipc)          ex_result = pc_rel;
        else if (op_jal || op_jalr) ex_result = pc_plus4;
        else                        ex_result = alu_res;
    end

    wire        in_load  = state == S_LOAD;
    wire        rf_we    = !rst && (in_load || (exec && !trap && writes_rd));
    wire [4:0]  rf_waddr = in_load ? ld_rd : rd;
    wire [31:0] rf_wdata = in_load ? ld_value : ex_result;

    always @(posedge clk) begin
        if (rf_we && rf_waddr != 5'd0)
            regs[rf_waddr] <= rf_wdata;
    end

    // ------------------------------------------------------------------
    // Control state
    // ------------------------------------------------------------------
    always @(posedge clk) begin
        if (rst) begin
            state        <= S_EXEC;
            pc           <= RESET_ADDR;
            halt_cause_q <= 4'd0;
        end else begin
            case (state)
                S_EXEC: begin
                    if (trap) begin
                        state        <= S_HALT;
                        halt_cause_q <= cause;
                    end else if (op_load) begin
                        state <= S_LOAD;
                        pc    <= pc_plus4;
                    end else begin
                        pc <= next_pc;
                    end
                end
                S_LOAD:  state <= S_EXEC;
                default: state <= S_HALT;
            endcase
        end
    end

    always @(posedge clk) begin
        if (do_ld) begin
            ld_rd     <= rd;
            ld_funct3 <= funct3;
            ld_off    <= ls_off;
        end
    end

    assign halted     = state == S_HALT;
    assign halt_cause = halt_cause_q;

`ifdef FIRN_RVFI
    // ------------------------------------------------------------------
    // RVFI: an instruction is reported in the cycle after it retires.
    // Non-loads retire in EXEC, loads at the end of LOAD.
    // ------------------------------------------------------------------
    wire uses_rs1 = op_jalr || op_branch || op_load || op_store || op_imm || op_reg;
    wire uses_rs2 = op_branch || op_store || op_reg;

    reg [63:0] insn_count;
    reg [31:0] ld_insn;
    reg [31:0] ld_pc;
    reg [4:0]  ld_rs1;
    reg [31:0] ld_rs1_val;
    reg [31:0] ld_addr;
    reg [3:0]  ld_rmask;

    always @(posedge clk) begin
        if (do_ld) begin
            ld_insn    <= insn;
            ld_pc      <= pc;
            ld_rs1     <= rs1;
            ld_rs1_val <= rs1_val;
            ld_addr    <= dmem_addr;
            ld_rmask   <= byte_mask;
        end
    end

    always @(posedge clk) begin
        if (rst) begin
            rvfi_valid <= 1'b0;
            insn_count <= 64'd0;
        end else if (exec && (trap || !op_load)) begin
            rvfi_valid     <= 1'b1;
            rvfi_order     <= insn_count;
            insn_count     <= insn_count + 64'd1;
            rvfi_insn      <= insn;
            rvfi_trap      <= trap;
            rvfi_halt      <= trap;
            rvfi_intr      <= 1'b0;
            rvfi_mode      <= 2'd3;
            rvfi_ixl       <= 2'd1;
            rvfi_rs1_addr  <= uses_rs1 ? rs1 : 5'd0;
            rvfi_rs2_addr  <= uses_rs2 ? rs2 : 5'd0;
            rvfi_rs1_rdata <= uses_rs1 ? rs1_val : 32'd0;
            rvfi_rs2_rdata <= uses_rs2 ? rs2_val : 32'd0;
            rvfi_rd_addr   <= (!trap && writes_rd) ? rd : 5'd0;
            rvfi_rd_wdata  <= (!trap && writes_rd && rd != 5'd0) ? ex_result : 32'd0;
            rvfi_pc_rdata  <= pc;
            rvfi_pc_wdata  <= trap ? pc : next_pc;
            rvfi_mem_addr  <= do_st ? dmem_addr : 32'd0;
            rvfi_mem_rmask <= 4'b0000;
            rvfi_mem_wmask <= dmem_we;
            rvfi_mem_rdata <= 32'd0;
            rvfi_mem_wdata <= do_st ? dmem_wdata : 32'd0;
        end else if (in_load) begin
            rvfi_valid     <= 1'b1;
            rvfi_order     <= insn_count;
            insn_count     <= insn_count + 64'd1;
            rvfi_insn      <= ld_insn;
            rvfi_trap      <= 1'b0;
            rvfi_halt      <= 1'b0;
            rvfi_intr      <= 1'b0;
            rvfi_mode      <= 2'd3;
            rvfi_ixl       <= 2'd1;
            rvfi_rs1_addr  <= ld_rs1;
            rvfi_rs2_addr  <= 5'd0;
            rvfi_rs1_rdata <= ld_rs1_val;
            rvfi_rs2_rdata <= 32'd0;
            rvfi_rd_addr   <= ld_rd;
            rvfi_rd_wdata  <= (ld_rd != 5'd0) ? ld_value : 32'd0;
            rvfi_pc_rdata  <= ld_pc;
            rvfi_pc_wdata  <= pc;
            rvfi_mem_addr  <= ld_addr;
            rvfi_mem_rmask <= ld_rmask;
            rvfi_mem_wmask <= 4'b0000;
            rvfi_mem_rdata <= dmem_rdata;
            rvfi_mem_wdata <= 32'd0;
        end else begin
            rvfi_valid <= 1'b0;
        end
    end
`endif

endmodule

`default_nettype wire
