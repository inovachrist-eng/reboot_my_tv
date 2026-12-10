// Ghidra 12.2 Headless script — Analyse complete d'U-Boot Allwinner H616 (0x4A000000, ARM32)
// Extrait : table complete des commandes U-Boot (cmd_tbl_t), XREFs USB/MMC/FAT/AVB/bootcmd,
// et decompilation des fonctions cles (AVB, boot, sunxi_flash, go, booti, mmc).
//@category TV98_H616

import java.io.*;
import java.nio.charset.StandardCharsets;
import java.util.*;
import ghidra.app.decompiler.*;
import ghidra.app.script.GhidraScript;
import ghidra.program.model.address.*;
import ghidra.program.model.listing.*;
import ghidra.program.model.mem.*;
import ghidra.program.model.symbol.*;

public class AnalyzeUBoot extends GhidraScript {

    private static final long BASE = 0x4A000000L;

    private String readCString(Memory mem, long addrVal, int maxLen) {
        try {
            Address a = toAddr(addrVal);
            if (!mem.contains(a)) return null;
            StringBuilder sb = new StringBuilder();
            for (int i = 0; i < maxLen; i++) {
                byte b = mem.getByte(a.add(i));
                if (b == 0) return sb.toString();
                if (b < 0x09 || (b > 0x0D && b < 0x20) || b > 0x7E) return null;
                sb.append((char) b);
            }
        } catch (Exception e) {
            return null;
        }
        return null;
    }

    private boolean isCodePtr(Memory mem, long addrVal) {
        long min = currentProgram.getMinAddress().getOffset();
        long max = currentProgram.getMaxAddress().getOffset();
        return addrVal >= min && addrVal < max && ((addrVal & 0x1L) == 0 || (addrVal & 0x1L) == 1);
    }

    private boolean isValidCmdName(String s) {
        if (s == null || s.length() < 1 || s.length() > 28) return false;
        for (int i = 0; i < s.length(); i++) {
            char c = s.charAt(i);
            boolean ok = (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_' || c == '-' || c == '.' || c == '?' || c == '[';
            if (!ok) return false;
        }
        return true;
    }

    private String decompileFunc(DecompInterface decomp, Function fn) {
        if (fn == null) return "// Function null\n";
        try {
            DecompileResults res = decomp.decompileFunction(fn, 30, monitor);
            if (res != null && res.decompileCompleted() && res.getDecompiledFunction() != null) {
                return res.getDecompiledFunction().getC();
            }
        } catch (Exception e) {
            return "// Decompile error: " + e.getMessage() + "\n";
        }
        return "// Decompile failed\n";
    }

    @Override
    public void run() throws Exception {
        String outPath = "D:\\CODAGE\\reboot_my_tv\\scratch_re\\ghidra_uboot_report.txt";
        PrintWriter out = new PrintWriter(new OutputStreamWriter(new FileOutputStream(outPath), StandardCharsets.UTF_8));
        Memory mem = currentProgram.getMemory();
        long minOff = currentProgram.getMinAddress().getOffset();
        long maxOff = currentProgram.getMaxAddress().getOffset();

        out.println("==========================================================================");
        out.println("RAPPORT GHIDRA 12.2 HEADLESS — U-Boot TV98 (Allwinner H616, 0x4A000000)");
        out.println("==========================================================================");
        out.printf("Programme : %s | Plage : 0x%X - 0x%X (%d octets)%n",
            currentProgram.getName(), minOff, maxOff, (maxOff - minOff + 1));
        out.printf("Fonctions detectees par auto-analyse : %d%n%n", currentProgram.getFunctionManager().getFunctionCount());

        // 1. Scan de la table des commandes U-Boot (struct cmd_tbl_s en 32-bit):
        //    char *name (4), int maxargs (4), int repeatable (4), int (*cmd)(...) (4), char *usage (4), char *help (4)
        //    Soit 24 octets (0x18) ou 28 octets (0x1C avec complete)
        out.println("=== 1. TABLE COMPLETE DES COMMANDES U-BOOT (_u_boot_list_2_cmd_*) ===");
        Map<String, String> foundCmds = new TreeMap<>();
        Map<String, Long> cmdHandlers = new TreeMap<>();

        for (long off = minOff; off <= maxOff - 24; off += 4) {
            try {
                long pName = Integer.toUnsignedLong(mem.getInt(toAddr(off)));
                int maxargs = mem.getInt(toAddr(off + 4));
                int repeatable = mem.getInt(toAddr(off + 8));
                long pCmd = Integer.toUnsignedLong(mem.getInt(toAddr(off + 12)));
                long pUsage = Integer.toUnsignedLong(mem.getInt(toAddr(off + 16)));
                long pHelp = Integer.toUnsignedLong(mem.getInt(toAddr(off + 20)));

                if (pName < minOff || pName >= maxOff) continue;
                if (maxargs < 0 || maxargs > 64) continue;
                if (repeatable != 0 && repeatable != 1) continue;
                if (pCmd < minOff || pCmd >= maxOff) continue;
                if (pUsage != 0 && (pUsage < minOff || pUsage >= maxOff)) continue;
                if (pHelp != 0 && (pHelp < minOff || pHelp >= maxOff)) continue;

                String name = readCString(mem, pName, 32);
                if (!isValidCmdName(name)) continue;
                String usage = (pUsage != 0) ? readCString(mem, pUsage, 160) : "";
                if (pUsage != 0 && (usage == null || usage.length() < 3)) continue;

                // Verification supplementaire : pHelp s'il existe doit etre une chaine ASCII
                if (pHelp != 0) {
                    String h = readCString(mem, pHelp, 64);
                    if (h == null) continue;
                }

                String line = String.format("  %-22s | tbl=0x%08X | fn=0x%08X | maxargs=%2d | %s",
                    name, off, pCmd, maxargs, usage.replace('\n', ' '));
                foundCmds.put(name, line);
                cmdHandlers.put(name, pCmd);
            } catch (Exception ignored) {
            }
        }

        out.printf("Total commandes enregistrees trouvees : %d%n", foundCmds.size());
        for (String line : foundCmds.values()) {
            out.println(line);
        }

        // 2. Recherche de chaines cles & XREFs (USB, MMC, SD, FAT, EXT4, AVB, VBMETA, BOOT, GO)
        out.println("\n=== 2. RECHERCHE CHAINES CLES & REFERENCES CODE (XREFs) ===");
        String[] keywords = {
            "sunxi_flash", "boot_normal", "distro_bootcmd", "verifiedbootstate",
            "avb_slot_verify", "vbmeta", "fastboot", "sunxi_usb", "ehci", "ohci",
            "usb_stor", "fatload", "ext4load", "mmc dev", "mmc read", "booti", "bootm",
            "boota", "boot_devices", "sdc0", "sdc2", "secure_os", "env_relocate"
        };

        Map<String, List<Address>> stringHits = new LinkedHashMap<>();
        byte[] allBytes = new byte[(int)(maxOff - minOff + 1)];
        mem.getBytes(currentProgram.getMinAddress(), allBytes);
        String latin1 = new String(allBytes, StandardCharsets.ISO_8859_1);

        ReferenceManager refMgr = currentProgram.getReferenceManager();
        FunctionManager fnMgr = currentProgram.getFunctionManager();

        for (String kw : keywords) {
            List<Address> hits = new ArrayList<>();
            int idx = 0;
            while ((idx = latin1.indexOf(kw, idx)) != -1) {
                hits.add(toAddr(minOff + idx));
                idx += kw.length();
                if (hits.size() >= 10) break;
            }
            stringHits.put(kw, hits);
            out.printf("  %-20s : %d occurrence(s)%n", kw, hits.size());
            for (Address a : hits) {
                // Chercher debut de la chaine (nul precedent)
                long sOff = a.getOffset();
                while (sOff > minOff && allBytes[(int)(sOff - 1 - minOff)] != 0) sOff--;
                Address strStart = toAddr(sOff);
                String full = readCString(mem, sOff, 100);
                ReferenceIterator refs = refMgr.getReferencesTo(strStart);
                List<String> callers = new ArrayList<>();
                while (refs.hasNext()) {
                    Reference r = refs.next();
                    Function f = fnMgr.getFunctionContaining(r.getFromAddress());
                    callers.add(String.format("0x%X(%s)", r.getFromAddress().getOffset(), f != null ? f.getName() : "no_fn"));
                }
                if (full != null) {
                    out.printf("    @0x%08X \"%s\" <- XREFs: %s%n", sOff, full.replace("\n", "\\n"), callers);
                }
            }
        }

        // 3. Decompilation des handlers de commandes critiques (go, booti, bootm, boota, sunxi_flash, mmc, fatload, ext4load, usb, fastboot, efex)
        out.println("\n=== 3. DECOMPILATION DES HANDLERS DE COMMANDES CRITIQUES ===");
        DecompInterface decomp = new DecompInterface();
        decomp.openProgram(currentProgram);

        String[] targetCmds = {"go", "booti", "bootm", "boota", "sunxi_flash", "mmc", "fatload", "ext4load", "usb", "efex", "fastboot", "env", "boot"};
        for (String cname : targetCmds) {
            if (!cmdHandlers.containsKey(cname)) {
                out.printf("\n--- Commande '%s' : ABSENTE de la table des commandes ---\n", cname);
                continue;
            }
            long fnAddrVal = cmdHandlers.get(cname) & ~1L;
            Address fnAddr = toAddr(fnAddrVal);
            Function fn = fnMgr.getFunctionAt(fnAddr);
            if (fn == null) {
                disassemble(fnAddr);
                fn = createFunction(fnAddr, "do_" + cname);
            }
            out.printf("\n--- Commande '%s' -> handler @0x%08X (%s) ---\n", cname, fnAddrVal, fn != null ? fn.getName() : "null");
            out.println(decompileFunc(decomp, fn));
        }

        decomp.dispose();
        out.close();
        println("RAPPORT GHIDRA GENERE : " + outPath);
    }
}
