// Ghidra 12.2 Headless — Decompilation ciblee Thumb-2 des handlers U-Boot TV98 (0x4A000000)
// Rapide (<20s avec -noanalysis) : desassemble uniquement les fonctions cles + leurs callees (profondeur 2)
//@category TV98_H616

import java.io.*;
import java.math.BigInteger;
import java.nio.charset.StandardCharsets;
import java.util.*;
import ghidra.app.cmd.disassemble.ArmDisassembleCommand;
import ghidra.app.decompiler.*;
import ghidra.app.script.GhidraScript;
import ghidra.program.model.address.*;
import ghidra.program.model.lang.Register;
import ghidra.program.model.listing.*;
import ghidra.program.model.mem.*;
import ghidra.program.model.symbol.*;

public class DecompileBootPath extends GhidraScript {

    private Function ensureFunction(long rawAddr, String name) throws Exception {
        boolean isThumb = (rawAddr & 1L) != 0;
        long clean = rawAddr & ~1L;
        Address addr = toAddr(clean);
        if (!currentProgram.getMemory().contains(addr)) return null;

        if (getInstructionAt(addr) == null) {
            ArmDisassembleCommand cmd = new ArmDisassembleCommand(addr, null, isThumb);
            cmd.applyTo(currentProgram, monitor);
        }

        FunctionManager fm = currentProgram.getFunctionManager();
        Function fn = fm.getFunctionAt(addr);
        if (fn == null) {
            fn = createFunction(addr, name);
        } else if (name != null && fn.getName().startsWith("FUN_")) {
            try { fn.setName(name, SourceType.USER_DEFINED); } catch (Exception ignored) {}
        }
        return fn;
    }

    private String decompile(DecompInterface decomp, Function fn) {
        if (fn == null) return "// [null function]\n";
        try {
            DecompileResults res = decomp.decompileFunction(fn, 25, monitor);
            if (res != null && res.decompileCompleted() && res.getDecompiledFunction() != null) {
                return res.getDecompiledFunction().getC();
            }
            return "// [decompile failed: " + (res != null ? res.getErrorMessage() : "null") + "]\n";
        } catch (Exception e) {
            return "// [exception: " + e.getMessage() + "]\n";
        }
    }

    @Override
    public void run() throws Exception {
        String outPath = "D:\\CODAGE\\reboot_my_tv\\scratch_re\\ghidra_bootpath_decompiled.txt";
        PrintWriter out = new PrintWriter(new OutputStreamWriter(new FileOutputStream(outPath), StandardCharsets.UTF_8));

        // Adresses exactes extraites de _u_boot_list_2_cmd_* (bit 0 = 1 => Thumb-2)
        LinkedHashMap<String, Long> targets = new LinkedHashMap<>();
        targets.put("do_go",                0x4A007121L);
        targets.put("do_bootm",             0x4A00716DL);
        targets.put("do_bootd",             0x4A0072BDL);
        targets.put("do_source",            0x4A00740DL);
        targets.put("do_fatload",           0x4A00768FL);
        targets.put("do_mmc",               0x4A009B99L);
        targets.put("do_sunxi_card0_probe", 0x4A00A609L);
        targets.put("do_sunxi_flash",       0x4A00B4E5L);
        targets.put("do_efex",              0x4A00B61DL);
        targets.put("do_sunxi_fel",         0x4A00CA29L);
        targets.put("do_fastboot",          0x4A00AC09L);

        DecompInterface decomp = new DecompInterface();
        decomp.openProgram(currentProgram);

        out.println("==========================================================================");
        out.println("DECOMPILATION GHIDRA 12.2 (Thumb-2) — CHAINE DE BOOT U-BOOT TV98 H616");
        out.println("==========================================================================");

        Set<Long> visited = new HashSet<>();
        for (Map.Entry<String, Long> entry : targets.entrySet()) {
            String name = entry.getKey();
            long rawAddr = entry.getValue();
            Function fn = ensureFunction(rawAddr, name);
            out.printf("%n==================== %s @ 0x%08X ====================%n", name, rawAddr & ~1L);
            out.println(decompile(decomp, fn));
            if (fn != null) {
                visited.add(fn.getEntryPoint().getOffset());
                // Desassembler et decompiler les sous-fonctions directes de do_go, do_bootm, do_sunxi_flash, do_sunxi_card0_probe
                if (name.equals("do_go") || name.equals("do_bootm") || name.equals("do_sunxi_flash") || name.equals("do_sunxi_card0_probe")) {
                    Set<Function> callees = fn.getCalledFunctions(monitor);
                    int subCount = 0;
                    for (Function sub : callees) {
                        if (subCount >= 8) break;
                        long soff = sub.getEntryPoint().getOffset();
                        if (visited.contains(soff)) continue;
                        visited.add(soff);
                        subCount++;
                        out.printf("  --- callee of %s : %s @ 0x%08X ---%n", name, sub.getName(), soff);
                        out.println(decompile(decomp, sub));
                    }
                }
            }
        }

        // Chercher aussi la fonction qui appelle 'sunxi_avb' / 'avb_slot_verify' / 'arm_svc_run_os' via chaines
        out.println("\n==================== RECHERCHE CHAINES AVB / SMC / KERNEL JUMP ====================");
        Memory mem = currentProgram.getMemory();
        long minOff = currentProgram.getMinAddress().getOffset();
        byte[] bytes = new byte[(int) currentProgram.getMemory().getSize()];
        mem.getBytes(currentProgram.getMinAddress(), bytes);
        String s = new String(bytes, StandardCharsets.ISO_8859_1);
        for (String kw : new String[]{"verifiedbootstate", "vbmeta", "avb", "boot_normal", "sunxi_flash read", "Jump to", "Starting kernel", "arm_svc", "smc", "switch to", "secure_os"}) {
            int idx = 0, n = 0;
            while ((idx = s.indexOf(kw, idx)) != -1 && n < 8) {
                int start = idx;
                while (start > 0 && bytes[start - 1] != 0) start--;
                int end = idx;
                while (end < bytes.length && bytes[end] != 0 && end - start < 100) end++;
                String str = new String(bytes, start, end - start, StandardCharsets.ISO_8859_1).replace("\n", "\\n");
                out.printf("  [%s] @0x%08X : \"%s\"%n", kw, minOff + start, str);
                idx = end + 1;
                n++;
            }
        }

        decomp.dispose();
        out.close();
        println("OK: Decompilation ecrite dans " + outPath);
    }
}
