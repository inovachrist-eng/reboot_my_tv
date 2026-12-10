// Ghidra 12.2 Headless — Analyse profonde : AVB check, do_go_exec, bootcmd/env, et saut SMC AArch64
//@category TV98_H616

import java.io.*;
import java.nio.charset.StandardCharsets;
import java.util.*;
import ghidra.app.cmd.disassemble.ArmDisassembleCommand;
import ghidra.app.decompiler.*;
import ghidra.app.script.GhidraScript;
import ghidra.program.model.address.*;
import ghidra.program.model.listing.*;
import ghidra.program.model.mem.*;

public class DecompileDeepBoot extends GhidraScript {

    private Function ensureFn(long rawAddr, String name, boolean thumb) throws Exception {
        long clean = rawAddr & ~1L;
        Address addr = toAddr(clean);
        if (!currentProgram.getMemory().contains(addr)) return null;
        if (getInstructionAt(addr) == null) {
            new ArmDisassembleCommand(addr, null, thumb).applyTo(currentProgram, monitor);
        }
        FunctionManager fm = currentProgram.getFunctionManager();
        Function fn = fm.getFunctionAt(addr);
        if (fn == null) {
            fn = createFunction(addr, name);
        }
        return fn;
    }

    private String decomp(DecompInterface d, Function fn) {
        if (fn == null) return "// null\n";
        try {
            DecompileResults r = d.decompileFunction(fn, 25, monitor);
            if (r != null && r.decompileCompleted() && r.getDecompiledFunction() != null) {
                return r.getDecompiledFunction().getC();
            }
        } catch (Exception e) {
            return "// err: " + e.getMessage() + "\n";
        }
        return "// failed\n";
    }

    private List<Long> findLiteralPoolRefs(byte[] bytes, long base, long targetAddr) {
        List<Long> hits = new ArrayList<>();
        byte b0 = (byte)(targetAddr & 0xFF);
        byte b1 = (byte)((targetAddr >> 8) & 0xFF);
        byte b2 = (byte)((targetAddr >> 16) & 0xFF);
        byte b3 = (byte)((targetAddr >> 24) & 0xFF);
        for (int i = 0; i <= bytes.length - 4; i += 4) {
            if (bytes[i] == b0 && bytes[i+1] == b1 && bytes[i+2] == b2 && bytes[i+3] == b3) {
                hits.add(base + i);
            }
        }
        return hits;
    }

    private long findThumbFuncStart(byte[] bytes, long base, long poolAddr) {
        // Chercher prologue PUSH {..., lr} (Thumb-16 0xB5xx ou Thumb-32 0xE92D 0x4xxx) en remontant de <= 0x600 octets
        int off = (int)(poolAddr - base);
        int limit = Math.max(0, off - 0x600);
        for (int p = off - 2; p >= limit; p -= 2) {
            int hw1 = (bytes[p] & 0xFF) | ((bytes[p+1] & 0xFF) << 8);
            // Thumb-16 PUSH {..., lr}: 1011 0101 xxxx xxxx => (hw1 & 0xFF00) == 0xB500
            if ((hw1 & 0xFF00) == 0xB500) {
                return base + p;
            }
            // Thumb-32 PUSH.W {..., lr}: 0xE92D followed by 0x4xxx or 0x5xxx
            if (hw1 == 0xE92D && p + 3 < bytes.length) {
                int hw2 = (bytes[p+2] & 0xFF) | ((bytes[p+3] & 0xFF) << 8);
                if ((hw2 & 0x4000) != 0) {
                    return base + p;
                }
            }
        }
        return -1;
    }

    @Override
    public void run() throws Exception {
        String outPath = "D:\\CODAGE\\reboot_my_tv\\scratch_re\\ghidra_deep_boot.txt";
        PrintWriter out = new PrintWriter(new OutputStreamWriter(new FileOutputStream(outPath), StandardCharsets.UTF_8));
        Memory mem = currentProgram.getMemory();
        long base = currentProgram.getMinAddress().getOffset();
        byte[] bytes = new byte[(int) mem.getSize()];
        mem.getBytes(currentProgram.getMinAddress(), bytes);

        DecompInterface d = new DecompInterface();
        d.openProgram(currentProgram);

        // 1. Decompiler do_go_exec (0x4A007118) et avb/bootm verify (0x4A0067F4)
        out.println("=== 1. do_go_exec @ 0x4A007118 ===");
        out.println(decomp(d, ensureFn(0x4A007118L, "do_go_exec", true)));

        out.println("=== 2. bootm_verify_hook @ 0x4A0067F4 ===");
        Function fVer = ensureFn(0x4A0067F4L, "bootm_verify_hook", true);
        out.println(decomp(d, fVer));

        // 3. Trouver les fonctions qui referencent les chaines cles :
        //    - "Starting kernel ...%s\n\n" @ 0x4A07A0A7
        //    - "run setargs_mmc boot_normal" @ 0x4A0992EE
        //    - "run setargs_nand boot_normal" @ 0x4A09930A
        //    - "verifiedbootstate" @ 0x4A0992DC
        //    - "bootcmd"
        String s = new String(bytes, StandardCharsets.ISO_8859_1);
        LinkedHashMap<String, Long> strAddrs = new LinkedHashMap<>();
        strAddrs.put("Starting_kernel", 0x4A07A0A7L);
        strAddrs.put("run_setargs_mmc", 0x4A0992EEL);
        strAddrs.put("run_setargs_nand", 0x4A09930AL);
        strAddrs.put("verifiedbootstate", 0x4A0992DCL);

        // Chercher "bootcmd\0" exact et "arm_svc" / "sunxi_smc" / "boot_linux"
        int p = 0;
        while ((p = s.indexOf("\0bootcmd\0", p)) != -1) {
            strAddrs.put("bootcmd_" + Integer.toHexString((int)(base + p + 1)), base + p + 1);
            p += 8;
        }
        for (String kw : new String[]{"Jump to second Boot", "jump to", "arm_svc", "sunxi_smc", "run_os", "os_entry", "switch to aarch64"}) {
            int idx = s.toLowerCase().indexOf(kw.toLowerCase());
            if (idx != -1) {
                int st = idx;
                while (st > 0 && bytes[st-1] != 0) st--;
                strAddrs.put(kw.replace(' ', '_'), base + st);
            }
        }

        out.println("=== 3. FONCTIONS REFERENCANT LES CHAINES CLES (literal pool scan) ===");
        Set<Long> decompDone = new HashSet<>();
        for (Map.Entry<String, Long> e : strAddrs.entrySet()) {
            List<Long> pools = findLiteralPoolRefs(bytes, base, e.getValue());
            out.printf("%n--- String '%s' @ 0x%08X -> %d pool ref(s) ---%n", e.getKey(), e.getValue(), pools.size());
            for (long poolAddr : pools) {
                long fnStart = findThumbFuncStart(bytes, base, poolAddr);
                out.printf("  pool @ 0x%08X -> probable fnStart @ 0x%08X%n", poolAddr, fnStart);
                if (fnStart != -1 && !decompDone.contains(fnStart)) {
                    decompDone.add(fnStart);
                    Function fn = ensureFn(fnStart, "fn_" + e.getKey() + "_" + Long.toHexString(fnStart), true);
                    out.println(decomp(d, fn));
                }
            }
        }

        // 4. Scanner toutes les instructions SMC #0 (ARM: 0xE1600070, Thumb-32: 0xF7F0 0x8000) dans U-Boot !
        out.println("\n=== 4. INSTRUCTIONS SMC #0 DANS U-BOOT ===");
        for (int i = 0; i <= bytes.length - 4; i += 2) {
            int w = (bytes[i] & 0xFF) | ((bytes[i+1] & 0xFF) << 8) | ((bytes[i+2] & 0xFF) << 16) | ((bytes[i+3] & 0xFF) << 24);
            // ARM SMC #0 (0xE1600070) or Thumb-32 SMC #0 (hw1=0xF7F0, hw2=0x8000)
            boolean isArmSmc = (i % 4 == 0) && (w == 0xE1600070);
            int hw1 = (bytes[i] & 0xFF) | ((bytes[i+1] & 0xFF) << 8);
            int hw2 = (bytes[i+2] & 0xFF) | ((bytes[i+3] & 0xFF) << 8);
            boolean isThumbSmc = (hw1 == 0xF7F0 && hw2 == 0x8000);
            if (isArmSmc || isThumbSmc) {
                long smcAddr = base + i;
                out.printf("  SMC #0 (%s) @ 0x%08X%n", isArmSmc ? "ARM" : "Thumb32", smcAddr);
                long fnStart = isArmSmc ? smcAddr - 0x10 : findThumbFuncStart(bytes, base, smcAddr);
                if (fnStart >= base && !decompDone.contains(fnStart)) {
                    decompDone.add(fnStart);
                    Function fn = ensureFn(fnStart, "smc_fn_" + Long.toHexString(fnStart), !isArmSmc);
                    out.println(decomp(d, fn));
                }
            }
        }

        d.dispose();
        out.close();
        println("OK: Deep boot analysis written to " + outPath);
    }
}
