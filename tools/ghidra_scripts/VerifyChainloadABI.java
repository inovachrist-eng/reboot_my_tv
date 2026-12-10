// Ghidra 12.2 Headless — Verifier misc/boot-recovery auto-clear (0x4A003350),
// cleanup_before_linux (0x4A0029E4) et cache disable (0x4A000C7C) dans U-Boot TV98.
//@category TV98_H616

import java.io.*;
import java.nio.charset.StandardCharsets;
import ghidra.app.cmd.disassemble.ArmDisassembleCommand;
import ghidra.app.decompiler.*;
import ghidra.app.script.GhidraScript;
import ghidra.program.model.address.*;
import ghidra.program.model.listing.*;

public class VerifyChainloadABI extends GhidraScript {

    private Function ensureFn(long rawAddr, String name, boolean thumb) throws Exception {
        Address addr = toAddr(rawAddr & ~1L);
        if (getInstructionAt(addr) == null) {
            new ArmDisassembleCommand(addr, null, thumb).applyTo(currentProgram, monitor);
        }
        Function fn = currentProgram.getFunctionManager().getFunctionAt(addr);
        if (fn == null) fn = createFunction(addr, name);
        return fn;
    }

    private String decomp(DecompInterface d, Function fn) {
        if (fn == null) return "// null\n";
        try {
            DecompileResults r = d.decompileFunction(fn, 25, monitor);
            if (r != null && r.decompileCompleted() && r.getDecompiledFunction() != null) {
                return r.getDecompiledFunction().getC();
            }
        } catch (Exception e) { return "// err: " + e.getMessage() + "\n"; }
        return "// failed\n";
    }

    @Override
    public void run() throws Exception {
        String outPath = "D:\\CODAGE\\reboot_my_tv\\scratch_re\\ghidra_chainload_abi.txt";
        PrintWriter out = new PrintWriter(new OutputStreamWriter(new FileOutputStream(outPath), StandardCharsets.UTF_8));
        DecompInterface d = new DecompInterface();
        d.openProgram(currentProgram);

        Object[][] list = new Object[][] {
            { 0x4A003350L, "misc_bootcmd_handler", true },
            { 0x4A0029E4L, "cleanup_before_linux", true },
            { 0x4A000C7CL, "disable_caches_mmu", true },
            { 0x4A002630L, "sunxi_probe_secure_monitor", true },
            { 0x4A000B58L, "arm_svc_run_os_arm", false }
        };

        for (Object[] item : list) {
            long addr = (Long) item[0];
            String name = (String) item[1];
            boolean thumb = (Boolean) item[2];
            out.printf("=== %s @ 0x%08X (%s) ===%n", name, addr, thumb ? "Thumb" : "ARM");
            out.println(decomp(d, ensureFn(addr, name, thumb)));
        }

        d.dispose();
        out.close();
        println("OK: " + outPath);
    }
}
