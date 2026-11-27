// ============================================================================
//  cs2-affinity.cs
// ============================================================================
//
//  WHAT THIS PROGRAM DOES
//  ----------------------
//  This is a small "watcher" for Counter-Strike 2 (cs2.exe).
//
//  1. It waits for cs2.exe to start.
//  2. While CS2 is running, every 2 seconds it checks two things:
//       - Is CS2's priority set to High?
//       - Is CS2 restricted to the CPU cores we want?
//  3. If CS2 changed either setting, the watcher puts it back.
//  4. When CS2 closes, the watcher waits 15 seconds and then exits.
//
//  WHY IT HAS TO KEEP CHECKING
//  ---------------------------
//  CS2 changes its own CPU affinity while it starts up. A one-time script
//  that runs only once can be undone by the game. This watcher stays alive
//  and re-applies the setting, so the restriction sticks for the whole match.
//
//  KEY TERMS (for non-programmers)
//  -------------------------------
//  CPU / logical processor:
//      Windows sees each hardware thread as a "logical CPU". On a 16-thread
//      CPU with SMT on, there are 8 physical cores and 16 logical CPUs.
//
//  Physical core:
//      The real hardware core. With SMT on, one physical core shows up as
//      two logical CPUs (for example, logical CPU 0 and logical CPU 1).
//
//  SMT:
//      "Simultaneous Multithreading" (AMD calls it SMT, Intel calls it
//      Hyper-Threading). It makes one physical core appear as two logical
//      CPUs. If SMT is off, one physical core = one logical CPU.
//
//  Affinity mask:
//      A binary number where each bit represents one logical CPU.
//      Bit 0 = logical CPU 0, bit 1 = logical CPU 1, and so on.
//      A 1 means "this CPU is allowed", a 0 means "this CPU is not allowed".
//
//      Example for 16 logical CPUs:
//          0xFFFF = 1111111111111111 = all 16 CPUs allowed
//          0xFFFC = 1111111111111100 = CPUs 2-15 allowed, CPUs 0 and 1 blocked
//
//  Priority class:
//      How much attention Windows gives the process when several processes
//      want CPU time. "High" gives CS2 priority over normal programs.
//      "BelowNormal" is used for this watcher so it never competes with CS2.
//
//  IMPORTANT NUMBERS USED BELOW
//  ----------------------------
//      2000 ms  = check every 2 seconds
//      60000 ms = wait up to 60 seconds for CS2 to appear
//      15000 ms = exit 15 seconds after CS2 disappears
//      1 MB     = rotate the log if it grows larger than this
//
//  HOW TO REBUILD AFTER EDITING
//  ----------------------------
//  Comments do not change the program. If you ever change actual code, run:
//
//      C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe
//          /nologo /target:winexe /optimize+
//          /out:"%LOCALAPPDATA%\CS2Affinity\cs2-affinity.exe"
//          "%LOCALAPPDATA%\CS2Affinity\cs2-affinity.cs"
//
//  /target:winexe means "Windows program, no console window".
//  /optimize+   means "optimize the compiled code".
//
// ============================================================================


// "using" lines tell the compiler which built-in .NET libraries this file
// uses. They do not run any code by themselves.
using System;                       // Basic types: DateTime, IntPtr, Environment, etc.
using System.Diagnostics;           // Process class: read/set priority and affinity.
using System.IO;                    // File, Directory, Path: create folders and write logs.
using System.Runtime.InteropServices; // DllImport and Marshal: call a Windows API function.
using System.Threading;             // Thread.Sleep: pause the program between checks.


// A "class" is a container for code. This program only needs one class.
class Program
{
    // This variable holds the full path to the log file.
    // It is "static" because the helper methods below need to access it.
    // It is filled in inside Main() before any logging happens.
    static string logPath;


    // ------------------------------------------------------------------------
    //  WINDOWS API DECLARATION
    // ------------------------------------------------------------------------
    //
    // This tells C# that a function named GetLogicalProcessorInformationEx
    // exists inside the Windows system file kernel32.dll, and describes how
    // to call it. This is called "P/Invoke" (platform invoke).
    //
    // We use this Windows function because it can tell us the exact CPU
    // topology: which logical CPUs belong to which physical core. That is
    // how the program knows whether logical CPU 0 and 1 are two threads of
    // the same physical core (SMT on), or two separate physical cores
    // (SMT off).
    //
    // Parameters:
    //   relationshipType : which kind of information we want.
    //                      0 = RelationProcessorCore (physical core layout).
    //   buffer           : memory where Windows writes the answer.
    //                      IntPtr.Zero (null) means "just tell me the size".
    //   returnedLength   : on input, the size of the buffer;
    //                      on output, how many bytes Windows wrote/needs.
    //
    // "extern" means the function body is not in this file; Windows supplies it.
    // "SetLastError = true" asks Windows to record an error code if it fails.
    // This program does not read that error code, but the flag is harmless.
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool GetLogicalProcessorInformationEx(
        int relationshipType,
        IntPtr buffer,
        ref uint returnedLength);


    // ------------------------------------------------------------------------
    //  FIND THE AFFINITY MASK OF PHYSICAL CORE 0
    // ------------------------------------------------------------------------
    //
    // Goal: return a mask containing every logical CPU that belongs to the
    // same physical core as logical CPU 0.
    //
    // Examples:
    //   SMT on  (2 threads per core): 0x3 = binary 11  = logical CPUs 0 and 1
    //   SMT off (1 thread per core) : 0x1 = binary 01  = logical CPU 0 only
    //
    // Why physical core 0? The goal is to keep CS2 off the core that handles
    // most Windows background work. Logical CPU 0 is always part of that core,
    // so we find its physical core and block every thread of that core.
    static long GetCoreZeroMask()
    {
        // Step 1: ask Windows how many bytes of information it needs.
        // We pass 0 (null) as the buffer, so Windows only fills in "len".
        uint len = 0;
        GetLogicalProcessorInformationEx(0, IntPtr.Zero, ref len);

        // If Windows did not give us a size, fall back to the common SMT-on
        // assumption: core 0 = logical CPUs 0 and 1 (mask 0x3).
        // This should essentially never happen on a normal Windows PC.
        if (len == 0) return 3L;

        // Step 2: reserve a block of unmanaged memory large enough for the
        // answer. "Unmanaged" means it is outside the normal C# garbage-
        // collected memory, because the Windows API expects raw memory.
        IntPtr buffer = Marshal.AllocHGlobal((int)len);
        try
        {
            // Step 3: call Windows again, this time giving it the real buffer.
            // If the call fails, use the same 0x3 fallback.
            if (!GetLogicalProcessorInformationEx(0, buffer, ref len)) return 3L;

            // Step 4: walk through the returned records.
            //
            // Windows returns a sequence of variable-length records. Each
            // record starts with:
            //   offset 0 : Relationship (4 bytes) - what kind of record it is
            //   offset 4 : Size         (4 bytes) - how many bytes this record uses
            //
            // We start at offset 0 and jump forward by "size" after each record.
            int offset = 0;
            while (offset < len)
            {
                // Read the Size field of the current record.
                // It is a 32-bit integer at offset + 4.
                int size = Marshal.ReadInt32(buffer, offset + 4);

                // For a physical-core record, the layout after the 8-byte
                // header is:
                //   offset 8  : Flags            (1 byte)
                //   offset 9  : EfficiencyClass  (1 byte)
                //   offset 10 : Reserved         (20 bytes)
                //   offset 30 : GroupCount       (2 bytes, unsigned)
                //   offset 32 : GroupMask array  (16 bytes per entry)
                //
                // GroupCount is the number of CPU "groups" in this core record.
                // Most home PCs have one group, so this is usually 1.
                ushort groupCount = (ushort)Marshal.ReadInt16(buffer, offset + 30);

                // The first GroupMask entry starts right after GroupCount,
                // at offset + 32.
                int gaOffset = offset + 32;

                // Each GroupMask entry describes the CPUs in one group.
                // Its layout is 16 bytes:
                //   +0 : Mask      (8 bytes) - the actual affinity mask
                //   +8 : Group     (2 bytes) - group number
                //   +10: Reserved  (6 bytes)
                //
                // We read the 8-byte Mask and check whether bit 0 is set.
                // Bit 0 means "this mask includes logical CPU 0".
                for (int g = 0; g < groupCount; g++)
                {
                    long m = Marshal.ReadInt64(buffer, gaOffset + g * 16);

                    // If bit 0 is set, this is the physical core that contains
                    // logical CPU 0. Return its full mask (all its threads).
                    if ((m & 1L) != 0) return m;
                }

                // Not the record we want; move to the next one.
                offset += size;
            }
        }
        finally
        {
            // Step 5: always release the unmanaged memory, even if an error
            // happened above. "finally" guarantees this cleanup runs.
            Marshal.FreeHGlobal(buffer);
        }

        // If we walked all records and found nothing, use the fallback.
        return 3L;
    }


    // ------------------------------------------------------------------------
    //  WRITE A LINE TO THE LOG
    // ------------------------------------------------------------------------
    //
    // The log is a plain text file. Each line looks like:
    //   2026-11-27 02:27:04  PID 5172: priority -> High
    //
    // Logging is wrapped in try/catch because a logging problem (disk full,
    // file locked, permissions) must never crash the watcher. If writing
    // fails, the program simply continues without a log entry.
    static void Log(string message)
    {
        try
        {
            // DateTime.Now       = local date/time for human-readable logs.
            // ToString("...")    = format it as year-month-day hour:minute:second.
            // File.AppendAllText = add the line to the end of the file,
            //                      creating the file if it does not exist.
            // Environment.NewLine = the correct line break for Windows.
            File.AppendAllText(
                logPath,
                DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + "  " + message + Environment.NewLine);
        }
        catch
        {
            // Intentionally do nothing. A failed log write is not fatal.
        }
    }


    // ------------------------------------------------------------------------
    //  MAIN PROGRAM
    // ------------------------------------------------------------------------
    //
    // This is where the program starts. Everything above only defines helpers.
    static void Main()
    {
        // Environment.ProcessorCount = number of logical CPUs Windows sees.
        // On a 16-thread CPU with SMT on this is 16; with SMT off it is 8.
        int cpuCount = Environment.ProcessorCount;

        // Ask Windows for the mask of the physical core containing CPU 0.
        // SMT on  -> usually 0x3 (CPUs 0 and 1)
        // SMT off -> usually 0x1 (CPU 0 only)
        long coreZero = GetCoreZeroMask();

        // Build a mask with every logical CPU allowed, then remove core 0.
        //
        // (1L << cpuCount) - 1 creates cpuCount one-bits:
        //   cpuCount = 16 -> 0xFFFF
        //   cpuCount = 8  -> 0xFF
        //
        // The "cpuCount >= 64" check avoids shifting a 64-bit number by 64
        // or more, which is not valid in C#. A mask of -1L means "all 64 bits".
        // (This matters only on huge servers with more than 64 logical CPUs;
        // a normal desktop never reaches this branch.)
        long mask = cpuCount >= 64 ? -1L : ((1L << cpuCount) - 1);

        // "&=" means "keep only the bits that are set in both numbers".
        // "~coreZero" flips core 0's bits from 1 to 0, so those CPUs are
        // removed from the allowed mask.
        //
        // Example, SMT on:
        //   mask     = 0xFFFF = 1111111111111111
        //   coreZero = 0x0003 = 0000000000000011
        //   ~coreZero= 0xFFFC = 1111111111111100
        //   result   = 0xFFFC = CPUs 2-15 allowed
        mask &= ~coreZero; // exclude every thread of physical core 0

        // Count how many logical CPUs are in core 0. This is used only for
        // the log line ("smt=on" or "smt=off"). It does not affect the mask.
        int threadsPerCore = 0;
        for (int b = 0; b < 64; b++)
        {
            // (1L << b) creates a number with only bit b set.
            // If coreZero has that bit, count it.
            if ((coreZero & (1L << b)) != 0) threadsPerCore++;
        }

        // --------------------------------------------------------------------
        //  SET UP THE LOG FILE
        // --------------------------------------------------------------------
        //
        // Environment.SpecialFolder.LocalApplicationData = the user's
        // %LOCALAPPDATA% folder, for example:
        //   C:\Users\<you>\AppData\Local
        //
        // Path.Combine joins folder names with the correct backslash.
        string logDir = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "CS2Affinity");

        // Create the folder if it does not exist. If it already exists,
        // CreateDirectory does nothing. Errors are ignored.
        try { Directory.CreateDirectory(logDir); } catch { }

        // Full path to the log file.
        logPath = Path.Combine(logDir, "affinity.log");

        // Keep the log from growing forever. If it is already larger than
        // 1 MB (1024 * 1024 bytes), erase it before writing new entries.
        // This is a simple size cap, not a full log-rotation system.
        try
        {
            if (File.Exists(logPath) && new FileInfo(logPath).Length > 1024 * 1024)
                File.WriteAllText(logPath, string.Empty);
        }
        catch { }

        // --------------------------------------------------------------------
        //  LOWER THIS WATCHER'S OWN PRIORITY
        // --------------------------------------------------------------------
        //
        // The watcher only wakes up briefly every 2 seconds. Setting it to
        // BelowNormal ensures Windows always favors CS2 and other programs
        // if the CPU is busy. This is politeness, not a functional requirement.
        try
        {
            // Process.GetCurrentProcess() returns a Process object that
            // represents this very program. "using" disposes it afterward,
            // releasing the Windows handle.
            using (Process self = Process.GetCurrentProcess())
            {
                self.PriorityClass = ProcessPriorityClass.BelowNormal;
            }
        }
        catch
        {
            // If changing our own priority fails, keep going anyway.
        }

        // Write the first log line with the detected settings.
        //
        // {0:X} means "insert argument 0 as hexadecimal".
        // {1}   means "insert argument 1 as a normal number".
        // So the line might read:
        //   watcher started (mask=0xFFFC, cpus=16, core0=0x3, smt=on)
        Log(string.Format(
            "watcher started (mask=0x{0:X}, cpus={1}, core0=0x{2:X}, smt={3})",
            mask,
            cpuCount,
            coreZero,
            threadsPerCore > 1 ? "on" : "off"));

        // --------------------------------------------------------------------
        //  WAIT FOR CS2 TO APPEAR
        // --------------------------------------------------------------------
        //
        // The scheduled task fires when cs2.exe is created, but the process
        // can take a moment to become visible. The launch-option method starts
        // this watcher just before the game, so we also wait here.
        //
        // We wait up to 60 seconds, checking every 500 ms (half a second).
        // DateTime.UtcNow is used for measuring durations because it is not
        // affected by daylight-saving clock changes.
        DateTime deadline = DateTime.UtcNow.AddSeconds(60);
        while (Process.GetProcessesByName("cs2").Length == 0 && DateTime.UtcNow < deadline)
        {
            Thread.Sleep(500);
        }

        // --------------------------------------------------------------------
        //  MAIN WATCH LOOP
        // --------------------------------------------------------------------
        //
        // missingSince remembers when CS2 was last seen missing. It is
        // "DateTime?" (nullable) because it starts as null: "we have not
        // seen CS2 missing yet".
        DateTime? missingSince = null;

        // "while (true)" means loop forever until a "break" is reached.
        while (true)
        {
            // Ask Windows for all processes named "cs2".
            // Normally there is exactly one, but this code handles more.
            Process[] procs = Process.GetProcessesByName("cs2");

            if (procs.Length > 0)
            {
                // CS2 exists. Clear the missing timer.
                missingSince = null;

                // Check every cs2 process found.
                foreach (Process p in procs)
                {
                    try
                    {
                        // ----------------------------------------------------
                        //  PRIORITY
                        // ----------------------------------------------------
                        //
                        // ProcessPriorityClass.High is the same "High" you
                        // would see in Task Manager. If CS2 is not already
                        // High, set it and log the change.
                        //
                        // We check first so we do not write to the process
                        // every 2 seconds when nothing has changed. This keeps
                        // overhead and log noise down.
                        if (p.PriorityClass != ProcessPriorityClass.High)
                        {
                            p.PriorityClass = ProcessPriorityClass.High;
                            Log(string.Format("PID {0}: priority -> High", p.Id));
                        }

                        // ----------------------------------------------------
                        //  CPU AFFINITY
                        // ----------------------------------------------------
                        //
                        // ProcessorAffinity is an IntPtr (a pointer-sized
                        // integer). ToInt64() converts it to a normal 64-bit
                        // number so it can be compared with our "mask".
                        //
                        // If it does not match, CS2 (or something else) changed
                        // it. Set it back. The (IntPtr) cast converts our long
                        // mask back to the type the property expects.
                        if (p.ProcessorAffinity.ToInt64() != mask)
                        {
                            p.ProcessorAffinity = (IntPtr)mask;
                            Log(string.Format("PID {0}: affinity -> 0x{1:X}", p.Id, mask));
                        }
                    }
                    catch (Exception ex)
                    {
                        // If CS2 exits between the moment we list processes and
                        // the moment we try to change it, Windows throws an
                        // error. Log it and keep going; this is normal.
                        Log(string.Format("PID {0}: error: {1}", p.Id, ex.Message));
                    }
                    finally
                    {
                        // Always release the Process object's Windows handle,
                        // whether the try block succeeded or failed.
                        p.Dispose();
                    }
                }
            }
            else
            {
                // ------------------------------------------------------------
                //  CS2 IS NOT RUNNING
                // ------------------------------------------------------------
                //
                // Start a 15-second grace period. If CS2 comes back within
                // those 15 seconds (for example, the player restarts the game),
                // the timer is cleared above and the watcher keeps running.
                //
                // After 15 full seconds with no cs2.exe, break out of the loop
                // and let the program exit.
                if (missingSince == null)
                {
                    missingSince = DateTime.UtcNow;
                }
                else if ((DateTime.UtcNow - missingSince.Value).TotalSeconds >= 15)
                {
                    break;
                }
            }

            // Sleep for 2 seconds before the next check. While sleeping, the
            // process uses effectively 0% CPU. This is why the watcher is
            // lightweight even though it runs for the whole game session.
            Thread.Sleep(2000);
        }

        // Final log line. After this, Main() returns and the program exits.
        Log("watcher stopped (cs2 exited)");
    }
}
