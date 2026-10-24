import java.net.DatagramPacket;
import java.net.DatagramSocket;
import java.net.InetAddress;
import java.nio.charset.StandardCharsets;
import java.time.LocalTime;
import java.time.format.DateTimeFormatter;
import java.util.ArrayList;
import java.util.List;
import java.util.Scanner;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicLong;

/**
 * Witcher Online test bot: a headless fake player for solo-testing multiplayer
 * features. It connects to the server, follows a real player (mirrors their
 * position with a small offset), joins their party, and can emit kill-sync and
 * damage-sync events on command. It also logs server traffic.
 *
 * Usage:   java WOTestBot [host] [port] [botName]
 * Default: java WOTestBot 127.0.0.1 40000 TestBot
 *
 * Console commands:
 *   follow <name>   follow this player (default: first player seen)
 *   party <name>    claim membership in this player's party (default: followed)
 *   kill            emit a kill event at the followed player's position
 *   dmg <amount>    emit a damage event at the followed player's position
 *   log on|off      toggle full packet logging (MOVE spam off by default)
 *   status          show who we follow and the last known position
 *   quit            exit
 */
public class WOTestBot
{
    private static final DateTimeFormatter TS = DateTimeFormatter.ofPattern("HH:mm:ss.SSS");

    private static volatile String followName = null;
    private static volatile String partyLeader = null;
    private static volatile boolean verbose = false;

    private static final Object posLock = new Object();
    private static double px, py, pz, pw = 1.0, pheading;
    private static int parea = 1;
    private static volatile boolean hasPos = false;

    private static final AtomicInteger moveSeq = new AtomicInteger(1);
    private static final AtomicInteger killSeq = new AtomicInteger(0);
    private static final AtomicInteger dmgSeq = new AtomicInteger(0);

    private static volatile boolean assistMode = true;
    private static volatile double assistAmount = 150.0;
    private static volatile boolean followInCombat = false;
    // Where the bot stands relative to the followed player. 3 m (was 1.5/1.5) so a
    // monster biting the bot's ghost is clearly distinguishable from one biting you.
    private static volatile double followOffX = 3.0;
    private static volatile double followOffY = 0.0;

    private static volatile String killFields = "0\tnone\t0\t0\t0";
    private static volatile String dmgFields = "0\tnone\t0\t0\t0\t0";

    // Dev command channel (devCmd.ws): seq + "verb|arg|arg". Applied once per seq
    // increase by same-party receivers. "0 none" = nothing pending.
    // Starts from a time-based value, not 0: a restarted bot must exceed the seq a running
    // game already applied for this name. A fresh game baselines on it (devCmd is "none").
    private static volatile int devSeq = (int) ((System.currentTimeMillis() / 1000L) % 100_000_000L);
    private static volatile String devCmd = "none";
    // Commands queue here and are drained one per UPDATE4 so rapid-fire input
    // never overwrites an unsent command.
    private static final java.util.concurrent.ConcurrentLinkedQueue<String> devQueue = new java.util.concurrent.ConcurrentLinkedQueue<>();

    // Monster-position block: "count (hint x y z)*". Default: none.
    private static volatile String monsterFields = "0";
    // Reliable event channel (eventChannel.ws), UPDATE4 fields 29-33:
    // epoch seq type payload ack. The bot keeps a queue, repeats its oldest event until
    // the followed player acks it (or 5 s pass), and acks the player's events.
    // `hitme <amount>` queues a "hit" event: a monster hit the followed player's ghost.
    private static final Object evLock = new Object();
    private static final int evEpoch = 1 + (int) ((System.currentTimeMillis() / 1000L) % 999_999L);
    private static int evNextSeq = 0;
    private static int qlistVer = 0;
    // Last quest and quest-list payloads, resent when the followed game restarts (its copy is gone).
    private static volatile String lastQuestPayload = null;
    private static volatile String lastQlistTail = null;
    private static final java.util.ArrayDeque<String[]> evQueue = new java.util.ArrayDeque<>(); // {seq, type, payload}
    private static long evHeadFirstSent = 0;
    private static int evAckedByPeer = 0;     // highest of our seqs the followed player acked
    private static int peerEpoch = -1;        // followed player's epoch, -1 = not seen
    private static int peerLastApplied = 0;   // highest of their seqs we applied (= our ack)

    private static String eventFields()
    {
        synchronized (evLock)
        {
            long now = System.currentTimeMillis();
            while (!evQueue.isEmpty())
            {
                int headSeq = Integer.parseInt(evQueue.peekFirst()[0]);
                if (evHeadFirstSent != 0 && evAckedByPeer >= headSeq)
                {
                    log("event #" + headSeq + " acked by " + followName);
                    evQueue.pollFirst();
                    evHeadFirstSent = 0;
                }
                else if (evHeadFirstSent != 0 && now - evHeadFirstSent > 5000)
                {
                    log("event #" + headSeq + " given up (no ack in 5 s)");
                    evQueue.pollFirst();
                    evHeadFirstSent = 0;
                }
                else break;
            }
            String head = "0\tnone\tnone";
            if (!evQueue.isEmpty())
            {
                String[] e = evQueue.peekFirst();
                if (evHeadFirstSent == 0) evHeadFirstSent = now;
                head = e[0] + "\t" + e[1] + "\t" + e[2];
            }
            String ack = peerEpoch > 0 ? (followName + ":" + peerEpoch + ":" + peerLastApplied) : "none";
            return evEpoch + "\t" + head + "\t" + ack;
        }
    }

    // Classic EAreaName value (wire) -> Remastered area name (what GetCurrentArea returns).
    private static String areaName(int area)
    {
        switch (area)
        {
            case 1: return "AN_NMLandNovigrad";
            case 2: return "AN_Skellige_ArdSkellig";
            case 3: return "AN_Kaer_Morhen";
            case 4: return "AN_Prologue_Village";
            case 5: return "AN_Wyzima";
            case 6: return "AN_Island_of_Myst";
            case 7: return "AN_Spiral";
            case 8: return "AN_Prologue_Village_Winter";
            case 9: return "AN_Velen";
            case 11: return "AN_Bob";
            default: return "none";
        }
    }

    private static void queueEvent(String type, String payload)
    {
        synchronized (evLock)
        {
            evNextSeq++;
            evQueue.addLast(new String[] { String.valueOf(evNextSeq), type, payload });
            log("event #" + evNextSeq + " queued: " + type + " " + payload);
        }
    }

    // parts[] of an UPDATE4 from the followed player; logical field k is parts[3 + k].
    private static void readEvents(String username, String botName, String[] parts)
    {
        synchronized (evLock)
        {
            for (String entry : parts[36].split("/"))
            {
                String[] a = entry.split(":");
                if (a.length == 3 && a[0].equals(botName) && a[1].equals(String.valueOf(evEpoch)))
                    evAckedByPeer = Math.max(evAckedByPeer, Integer.parseInt(a[2]));
            }
            int epoch = Integer.parseInt(parts[32]);
            int seq = Integer.parseInt(parts[33]);
            if (epoch <= 0) return;
            if (epoch != peerEpoch)
            {
                if (peerEpoch > 0)
                {
                    log(username + " restarted (event epoch " + peerEpoch + " -> " + epoch + ")");
                    if (lastQlistTail != null) { qlistVer++; queueEvent("qlist", qlistVer + lastQlistTail); }
                    if (lastQuestPayload != null) queueEvent("quest", lastQuestPayload);
                }
                peerEpoch = epoch;
                peerLastApplied = seq > 0 ? seq - 1 : 0;
            }
            if (seq <= 0 || seq <= peerLastApplied) return;
            if (seq > peerLastApplied + 1) log("event gap from " + username + ": " + peerLastApplied + " -> " + seq);
            peerLastApplied = seq;
            String type = parts[34], payload = parts[35];
            if (type.equals("hit") && payload.startsWith(botName + "|"))
                log("HIT on my ghost (event #" + seq + " from " + username + "): " + payload.substring(botName.length() + 1));
            else
                log("EVENT #" + seq + " from " + username + ": " + type + " " + payload);
        }
    }
    private static int lastKillSeqSeen = -1;
    private static int lastDmgSeqSeen = -1;
    private static volatile double monOffX = 5.0, monOffY = 0.0;
    private static volatile String monHint = "none";
    private static volatile boolean reportMonster = false;
    private static volatile int monState = 0;        // 0 idle, 1 moving, 2 attacking
    private static volatile double monHeading = 0.0; // yaw degrees

    private static final AtomicBoolean running = new AtomicBoolean(true);
    private static final AtomicLong packetsIn = new AtomicLong(0);

    public static void main(String[] args) throws Exception
    {
        String host = args.length > 0 ? args[0] : "127.0.0.1";
        int port = args.length > 1 ? Integer.parseInt(args[1]) : 40000;
        String botName = args.length > 2 ? args[2] : "TestBot";

        InetAddress addr = InetAddress.getByName(host);
        DatagramSocket socket = new DatagramSocket();

        log("WOTestBot '" + botName + "' -> " + host + ":" + port);
        log("waiting for a player to follow... (type 'help' for commands)");

        Thread recv = new Thread(() -> receiveLoop(socket, botName));
        recv.setDaemon(true);
        recv.start();

        Thread send = new Thread(() -> sendLoop(socket, addr, port, botName));
        send.setDaemon(true);
        send.start();

        Thread cmdFile = new Thread(() -> commandFileLoop(socket));
        cmdFile.setDaemon(true);
        cmdFile.start();

        Thread assist = new Thread(() -> {
            while (running.get())
            {
                try { Thread.sleep(2000); } catch (InterruptedException e) { return; }
                if (assistMode && followInCombat && hasPos)
                {
                    emitDamage(assistAmount);
                }
            }
        });
        assist.setDaemon(true);
        assist.start();

        Scanner in = new Scanner(System.in);
        while (running.get() && in.hasNextLine())
        {
            handleCommand(in.nextLine(), socket);
        }

        // stdin closed (headless launch): keep serving botcmd.txt until 'quit'.
        while (running.get())
        {
            try { Thread.sleep(1000); } catch (InterruptedException e) { break; }
        }
    }

    /** Queue a dev command for the game; the next UPDATE4 carries it with a new seq. */
    private static void sendDevCmd(String cmd)
    {
        if (partyLeader == null)
        {
            log("dev cmd ignored: not in a party yet (no player followed)");
            return;
        }
        devQueue.add(cmd.replace('\t', ' ').replace(' ', '_'));
        log("dev cmd queued: " + cmd + " (" + devQueue.size() + " pending)");
    }

    /** Watches botcmd.txt next to the class file; executes and clears it. */
    private static void commandFileLoop(DatagramSocket socket)
    {
        java.io.File f = new java.io.File("server/tools/botcmd.txt");
        if (!f.exists()) f = new java.io.File("botcmd.txt");
        log("watching command file: " + f.getAbsolutePath());

        while (running.get())
        {
            try
            {
                Thread.sleep(500);
                if (!f.exists() || f.length() == 0) continue;

                java.util.List<String> lines = java.nio.file.Files.readAllLines(f.toPath(), StandardCharsets.UTF_8);
                java.nio.file.Files.write(f.toPath(), new byte[0]);

                for (String line : lines)
                {
                    if (!line.trim().isEmpty())
                    {
                        log("[file] " + line.trim());
                        handleCommand(line, socket);
                    }
                }
            }
            catch (Exception e)
            {
                if (running.get()) log("cmdfile error: " + e.getMessage());
            }
        }
    }

    private static void handleCommand(String line, DatagramSocket socket)
    {
        line = line.trim();
        if (line.isEmpty()) return;
        String[] parts = line.split("\\s+");
        {

            switch (parts[0].toLowerCase())
            {
                case "quit":
                case "exit":
                    running.set(false);
                    socket.close();
                    return;

                case "follow":
                    if (parts.length > 1) { followName = parts[1]; log("following " + followName); }
                    break;

                case "party":
                    if (parts.length > 1) { partyLeader = parts[1]; log("party leader = " + partyLeader); }
                    break;

                case "kill":
                {
                    if (!hasPos) { log("no position known yet"); break; }
                    emitKill();
                    break;
                }

                case "dmg":
                {
                    if (!hasPos) { log("no position known yet"); break; }
                    double amount = parts.length > 1 ? Double.parseDouble(parts[1]) : 100.0;
                    emitDamage(amount);
                    break;
                }

                case "killin":
                {
                    if (!hasPos) { log("no position known yet"); break; }
                    int delay = parts.length > 1 ? Integer.parseInt(parts[1]) : 5;
                    log("kill event in " + delay + "s — alt-tab into the game!");
                    scheduleAfter(delay, WOTestBot::emitKill);
                    break;
                }

                case "dmgin":
                {
                    if (!hasPos) { log("no position known yet"); break; }
                    int delay = parts.length > 1 ? Integer.parseInt(parts[1]) : 5;
                    double amount = parts.length > 2 ? Double.parseDouble(parts[2]) : 100.0;
                    log("damage event (" + amount + ") in " + delay + "s — alt-tab into the game!");
                    scheduleAfter(delay, () -> emitDamage(amount));
                    break;
                }

                case "assist":
                {
                    assistMode = parts.length > 1 && parts[1].equalsIgnoreCase("on");
                    if (parts.length > 2) assistAmount = Double.parseDouble(parts[2]);
                    log("assist mode " + (assistMode ? ("ON (" + assistAmount + " dmg every 2s while you fight)") : "OFF"));
                    break;
                }

                case "spawnmon":
                {
                    // Report a fake monster at (followed player + offset) so nudge /
                    // puppeting is observable solo.
                    // Usage: spawnmon [hint] [offX] [offY] [state] [heading]
                    monHint = parts.length > 1 ? parts[1] : "none";
                    if (parts.length > 2) monOffX = Double.parseDouble(parts[2]);
                    if (parts.length > 3) monOffY = Double.parseDouble(parts[3]);
                    if (parts.length > 4) monState = Integer.parseInt(parts[4]);
                    if (parts.length > 5) monHeading = Double.parseDouble(parts[5]);
                    reportMonster = true;
                    log("reporting monster '" + monHint + "' at player + (" + monOffX + "," + monOffY + ") state=" + monState + " heading=" + monHeading);
                    break;
                }

                case "hitme":
                {
                    // hitme <amount> — relay a physical hit (type code 1) on the followed
                    // player from the nearest monster to their position.
                    if (!hasPos) { log("no position known yet"); break; }
                    double amount = parts.length > 1 ? Double.parseDouble(parts[1]) : 100.0;
                    String payload;
                    synchronized (posLock)
                    {
                        payload = followName + "|1:" + amount + "|none|" + px + "|" + py + "|" + pz;
                    }
                    queueEvent("hit", payload);
                    break;
                }

                case "questme":
                {
                    // questme [questKey] [objective words...] — pretend the bot tracks a quest
                    // whose objective pin is 20 m east of the followed player (questShare.ws).
                    if (!hasPos) { log("no position known yet"); break; }
                    String key = parts.length > 1 ? parts[1] : "bot_fake_quest";
                    StringBuilder obj = new StringBuilder();
                    for (int i = 2; i < parts.length; i++) { if (obj.length() > 0) obj.append('~'); obj.append(parts[i]); }
                    if (obj.length() == 0) obj.append("Follow~the~bot");
                    String payload;
                    synchronized (posLock)
                    {
                        String title = key.equals("bot_side_1") ? "The~Bot's~Errand"
                                : key.equals("bot_contract_1") ? "Contract:~Wolves~of~the~Bot" : "Bot~Test~Quest";
                        payload = key + "|bot_fake_objective|" + title + "|" + obj + "|" + areaName(parea)
                                + "|" + (px + 20) + "|" + py + "|1";
                    }
                    lastQuestPayload = payload;
                    queueEvent("quest", payload);
                    break;
                }

                case "questlistme":
                {
                    // questlistme — pretend the bot has three active quests (partyQuests.ws):
                    // one the player shares (Q001 Find Yennefer), two only the bot has.
                    lastQlistTail = "|0|1|"
                            + "Q001~Find~Yennefer^Lilac~and~Gooseberries^0;"
                            + "bot_side_1^The~Bot's~Errand^2^2@Find~the~bot's~sword#1@Return~the~sword~to~the~bot;"
                            + "bot_contract_1^Contract:~Wolves~of~the~Bot^3^1@Kill~wolves~2/5";
                    qlistVer++;
                    queueEvent("qlist", qlistVer + lastQlistTail);
                    break;
                }

                case "gear":
                    // gear on|off — copy the followed player's equipment so the ghost is visible (default on)
                    mirrorGear = parts.length < 2 || parts[1].equalsIgnoreCase("on");
                    log("gear mirroring " + (mirrorGear ? "ON" : "OFF") + (gearFields == null ? " (nothing captured yet)" : ""));
                    break;

                case "offset":
                    // offset <x> <y> — where the bot stands relative to the followed player (default 3 0)
                    if (parts.length > 1) followOffX = Double.parseDouble(parts[1]);
                    if (parts.length > 2) followOffY = Double.parseDouble(parts[2]);
                    log("follow offset = (" + followOffX + "," + followOffY + ")");
                    break;

                case "monstate":
                    // monstate <0|1|2> — change the reported state live (2 = attacking)
                    if (parts.length > 1) monState = Integer.parseInt(parts[1]);
                    log("reported monster state = " + monState);
                    break;

                case "monheading":
                    // monheading <deg> — change the reported heading live
                    if (parts.length > 1) monHeading = Double.parseDouble(parts[1]);
                    log("reported monster heading = " + monHeading);
                    break;

                case "stopmon":
                    reportMonster = false;
                    monsterFields = "0";
                    log("stopped reporting monster");
                    break;

                case "spawn":
                {
                    // spawn [template=wolf] [count=1] [distance=4] -> dev cmd "spawn|t|n|d"
                    String t = parts.length > 1 ? parts[1] : "wolf";
                    String n = parts.length > 2 ? parts[2] : "1";
                    String d = parts.length > 3 ? parts[3] : "4";
                    sendDevCmd("spawn|" + t + "|" + n + "|" + d);
                    break;
                }

                case "lobbies":
                {
                    // lobbies — listen 3 s for in-game lobby beacons (HostRelay.cpp, UDP 40001)
                    new Thread(() -> {
                        try (java.net.DatagramSocket ls = new java.net.DatagramSocket(null))
                        {
                            ls.setReuseAddress(true);
                            ls.bind(new java.net.InetSocketAddress(40001));
                            ls.setSoTimeout(500);
                            long until = System.currentTimeMillis() + 3000;
                            java.util.Set<String> seen = new java.util.HashSet<>();
                            byte[] b = new byte[1024];
                            while (System.currentTimeMillis() < until)
                            {
                                java.net.DatagramPacket p = new java.net.DatagramPacket(b, b.length);
                                try { ls.receive(p); } catch (java.net.SocketTimeoutException te) { continue; }
                                String s = new String(p.getData(), 0, p.getLength(), java.nio.charset.StandardCharsets.UTF_8);
                                String beaconLine = p.getAddress().getHostAddress() + " -> " + s.replace('\t', '|');
                                if (seen.add(beaconLine)) log("lobby beacon: " + beaconLine);
                            }
                            if (seen.isEmpty()) log("lobby beacon: none heard in 3 s");
                        }
                        catch (Exception e) { log("lobbies: " + e); }
                    }, "lobbies").start();
                    break;
                }

                case "cmd":
                {
                    // cmd <verb> [args...] -> "verb|arg|arg" verbatim; the game's
                    // WO_RunDevCmd dispatches it. Add verbs there, not here.
                    if (parts.length < 2) { log("usage: cmd <verb> [args...]"); break; }
                    StringBuilder sb = new StringBuilder(parts[1]);
                    for (int i = 2; i < parts.length; i++) sb.append('|').append(parts[i]);
                    sendDevCmd(sb.toString());
                    break;
                }

                case "log":
                    verbose = parts.length > 1 && parts[1].equalsIgnoreCase("on");
                    log("full logging " + (verbose ? "ON" : "OFF"));
                    break;

                case "status":
                    synchronized (posLock)
                    {
                        log("follow=" + followName + " offset=(" + followOffX + "," + followOffY + ") party=" + partyLeader + " pos=(" + px + "," + py + "," + pz + ") area=" + parea + " packetsIn=" + packetsIn.get());
                    }
                    break;

                case "help":
                    log("commands: lobbies | follow <name> | offset <x> <y> | gear on/off | hitme <amount> | questme [key] [objective...] | questlistme | party <name> | kill | dmg <amount> | killin <sec> | dmgin <sec> <amount> | assist on/off [amount] | spawnmon [hint] [offX] [offY] [state] [heading] | monstate <0|1|2> | monheading <deg> | stopmon | spawn [template] [count] [dist] | cmd <verb> [args...] | log on/off | status | quit");
                    log("dev verbs (devCmd.ws): spawn|template|count|dist, dbg|text, nudgetest|offX|offY, killnearest|hint, dmgnearest|amount|hint, puppet|0/1, puppetmode|0-4");
                    break;

                default:
                    log("unknown command (try 'help')");
            }
        }
    }

    private static void receiveLoop(DatagramSocket socket, String botName)
    {
        byte[] buf = new byte[8192];
        while (running.get())
        {
            try
            {
                DatagramPacket packet = new DatagramPacket(buf, buf.length);
                socket.receive(packet);
                packetsIn.incrementAndGet();

                String msg = new String(packet.getData(), packet.getOffset(), packet.getLength(), StandardCharsets.UTF_8);
                String[] parts = msg.split("\t", -1);
                if (parts.length < 3) { if (verbose) log("<< " + msg); continue; }

                String opcode = parts[0];
                String username = parts[2];

                if (username.equals(botName))
                {
                    if (verbose) log("<< (self echo) " + opcode);
                    continue;
                }

                if (followName == null)
                {
                    followName = username;
                    log("now following first seen player: " + username);
                }
                if (partyLeader == null && username.equals(followName))
                {
                    partyLeader = username;
                    log("party leader = " + partyLeader);
                }

                if ((opcode.equals("UPDATE1A") || opcode.equals("UPDATE1B")) && username.equals(followName) && parts.length >= 5)
                {
                    captureGear(opcode, parts);
                }

                // Kill / damage sync reports from the followed player (UPDATE4 16-20, 21-26),
                // so "our hits on X are sent" can be checked without a second game.
                if (opcode.equals("UPDATE4") && username.equals(followName) && parts.length >= 30)
                {
                    try
                    {
                        int kSeq = Integer.parseInt(parts[19]);
                        if (kSeq != lastKillSeqSeen)
                        {
                            boolean first = lastKillSeqSeen < 0;
                            lastKillSeqSeen = kSeq;
                            if (!first && kSeq > 0)
                                log("KILL report #" + kSeq + " from " + username + ": " + parts[20] + " at (" + parts[21] + "," + parts[22] + ")");
                        }
                        int dSeq = Integer.parseInt(parts[24]);
                        if (dSeq != lastDmgSeqSeen)
                        {
                            boolean first = lastDmgSeqSeen < 0;
                            lastDmgSeqSeen = dSeq;
                            if (!first && dSeq > 0)
                                log("DMG report #" + dSeq + " from " + username + ": " + parts[25] + " amount=" + parts[29]);
                        }
                    }
                    catch (NumberFormatException ignored) { }
                }

                // Reliable event channel: UPDATE4 fields 29-33 = parts[32..36].
                if (opcode.equals("UPDATE4") && username.equals(followName) && parts.length >= 37)
                {
                    try { readEvents(username, botName, parts); }
                    catch (NumberFormatException ignored) { }
                }

                if (opcode.equals("UPDATE1A") && username.equals(followName) && parts.length >= 16)
                {
                    // logical field 10 (inCombat) sits at parts[15]:
                    // [0]op [1]pid [2]user [3]updSeq [4]movSeq [5..11]movement [12]inGame [13]held [14]offhand [15]inCombat
                    boolean combat = parts[15].equalsIgnoreCase("true");
                    if (combat != followInCombat)
                    {
                        followInCombat = combat;
                        log(followName + (combat ? " entered combat" : " left combat") + (assistMode ? " (assisting)" : ""));
                    }
                }
                else if (opcode.equals("MOVE") && username.equals(followName) && parts.length >= 11)
                {
                    synchronized (posLock)
                    {
                        // fields: seq x y z w heading speed area
                        px = Double.parseDouble(parts[4]);
                        py = Double.parseDouble(parts[5]);
                        pz = Double.parseDouble(parts[6]);
                        pw = Double.parseDouble(parts[7]);
                        pheading = Double.parseDouble(parts[8]);
                        parea = (int) Double.parseDouble(parts[10]);
                        hasPos = true;
                    }
                    if (verbose) log("<< MOVE " + username + " (" + px + "," + py + "," + pz + ") area=" + parea);
                }
                else if (verbose)
                {
                    log("<< " + opcode + " " + username + " | " + msg);
                }
            }
            catch (Exception e)
            {
                if (running.get()) log("recv error: " + e.getMessage());
            }
        }
    }

    // Gear mirroring: the bot's ghost renders as an empty body (only the neck) when
    // UPDATE1 fields 50-61 are "none". Copy the followed player's equipment names
    // instead, so the ghost is visible and its reactions can be judged by eye.
    // A real client splits UPDATE1 into 1A + 1B halves (same updSeq); fields are
    // the concatenation of both halves from parts[5] on.
    private static volatile boolean mirrorGear = true;
    private static volatile String gearFields = null;   // 12 tab-joined names, or null
    private static String[] last1A = null;
    private static String[] last1B = null;

    private static void captureGear(String opcode, String[] parts)
    {
        if (opcode.equals("UPDATE1A")) last1A = parts; else last1B = parts;
        if (last1A == null) return;

        List<String> fields = new ArrayList<>();
        for (int i = 5; i < last1A.length; i++) fields.add(last1A[i]);
        if (fields.size() < 62)
        {
            // Needs the matching second half.
            if (last1B == null || !last1B[3].equals(last1A[3])) return;
            for (int i = 5; i < last1B.length; i++) fields.add(last1B[i]);
        }
        if (fields.size() < 62) return;

        String g = String.join("\t", fields.subList(50, 62));
        if (!g.equals(gearFields))
        {
            gearFields = g;
            log("mirroring gear: " + g.replace('\t', ' '));
        }
    }

    private static final AtomicInteger update1Seq = new AtomicInteger(1);

    /**
     * UPDATE1 carries the full player state (73 fields, see WO_ApplyUpdate1 in
     * client.ws) and is the only packet that makes the game create the remote
     * player. The bot sends a plausible minimal version: position + idle flags,
     * "none" for all appearance names. The 1B half may be empty — the game
     * client only pairs the sequence numbers and concatenates the halves.
     */
    private static String buildUpdate1A(String botName, double bx, double by, double bz, double bw, int area, int updSeq, int movSeq)
    {
        StringBuilder sb = new StringBuilder();
        sb.append("UPDATE1A\t").append(botName).append("\t").append(updSeq).append("\t").append(movSeq);
        // 0-6: x y z w heading speed area
        sb.append("\t").append(bx).append("\t").append(by).append("\t").append(bz).append("\t").append(bw);
        sb.append("\t0\t0\t").append(area);
        // 7-13: clientInGame heldItem offhandItem inCombat isSwimming curState lastJumpTime
        sb.append("\ttrue\tnone\tnone\tfalse\tfalse\tExploration\t0");
        // 14-22: jumpType climbType isDiving isFalling lastLight lastHeavy lastDodge lastRoll isGuarded
        sb.append("\t0\t0\tfalse\tfalse\t0\t0\t0\t0\tfalse");
        // 23-28: lastHit lastParry lastFinisher finisherMonster signType lastSign
        sb.append("\t0\t0\t0\tfalse\t0\t0");
        // 29-36: isSailing isMounted horseSpeed aimingCrossbow isLadder currentState bombSelected isAlive
        sb.append("\tfalse\tfalse\t0\tfalse\tfalse\tnone\tfalse\ttrue");
        // 37-41: lastEmote lastEmoteTime lastChatTime lastChat chillOutAnim
        sb.append("\t-1\t0\t0\tnone\tnone");
        // 42-49: yaw stamina swirling rend channeling menuName lastActionTime lastAction
        sb.append("\t0\t100\tfalse\tfalse\tfalse\tnone\t0\t0");
        // 50-61: steel silver armor gloves pants boots head hair steelScab silverScab crossbow mask
        String gear = gearFields;
        if (mirrorGear && gear != null)
            sb.append("\t").append(gear);
        else
            sb.append("\tnone\tnone\tnone\tnone\tnone\tnone\tnone\tnone\tnone\tnone\tnone\tnone");
        // 62-68: isRiding ridingPlayerId outgoingTradeTo outgoingTradeItem outgoingTradePrice outgoingTradeFlag horseAppearance
        sb.append("\tfalse\t0\tnone\tnone\t0\t0\tnone");
        // 69-72: morphActive morphType morphAppearance morphRotation
        sb.append("\tfalse\tnone\tnone\t0");
        return sb.toString();
    }

    private static void sendLoop(DatagramSocket socket, InetAddress addr, int port, String botName)
    {
        long lastUpdate4 = 0;
        long lastUpdate1 = 0;
        boolean registered = false;

        while (running.get())
        {
            try
            {
                Thread.sleep(100);
                long now = System.currentTimeMillis();

                if (!hasPos)
                {
                    // Registration heartbeat: the server only broadcasts to
                    // endpoints it has heard from, so announce ourselves even
                    // before we know where anyone is.
                    if (now - lastUpdate1 >= 500)
                    {
                        lastUpdate1 = now;
                        send(socket, addr, port, "MOVE\t" + botName + "\t" + moveSeq.getAndIncrement() + "\t0\t0\t0\t1\t0\t0\t1");
                        if (!registered)
                        {
                            registered = true;
                            log("sent registration packets, waiting for broadcasts...");
                        }
                    }
                    continue;
                }

                String move;
                String update1a = null;
                String update1b = null;
                String update4 = null;

                synchronized (posLock)
                {
                    double bx = px + followOffX;
                    double by = py + followOffY;
                    int movSeq = moveSeq.getAndIncrement();

                    move = "MOVE\t" + botName + "\t" + movSeq + "\t"
                            + bx + "\t" + by + "\t" + pz + "\t" + pw + "\t" + pheading + "\t0\t" + parea;

                    if (now - lastUpdate1 >= 500)
                    {
                        lastUpdate1 = now;
                        int useq = update1Seq.getAndIncrement();
                        update1a = buildUpdate1A(botName, bx, by, pz, pw, parea, useq, movSeq);
                        update1b = "UPDATE1B\t" + botName + "\t" + useq + "\t" + movSeq;
                    }

                    if (now - lastUpdate4 >= 250 && partyLeader != null)
                    {
                        lastUpdate4 = now;
                        // Field order mirrors wo_get4 in client.ws:
                        // inParty joinedParty weather day hour minute second
                        // lastDialogIndex lastDialogCount dialogChoices dialogChoicesActive
                        // armorDye gloveDye pantDye bootDye health
                        // killSeq killHint killX killY killZ
                        // dmgSeq dmgHint dmgX dmgY dmgZ dmgAmount
                        if (reportMonster)
                        {
                            // The client ASI drops an UPDATE4 whose fields equal the previous
                            // one from the same sender, so a report at a fixed offset from a
                            // standing player would never arrive. 1 cm of alternating jitter
                            // keeps every packet distinct.
                            double jitter = ((System.nanoTime() / 250_000_000L) & 1) == 0 ? 0.01 : -0.01;
                            monsterFields = "1\t" + monHint + "\t" + (px + monOffX + jitter) + "\t" + (py + monOffY) + "\t" + pz
                                    + "\t" + monHeading + "\t" + monState;
                        }
                        else
                            monsterFields = "0";

                        // devSeq devCmd
                        // monCount (hint x y z)*
                        String next = devQueue.poll();
                        if (next != null)
                        {
                            devCmd = next;
                            devSeq++;
                            log("dev cmd #" + devSeq + " sent: " + devCmd);
                        }

                        update4 = "UPDATE4\t" + botName + "\t"
                                + "true\t" + partyLeader + "\tnone\t0\t0\t0\t0\t"
                                + "-1\t0\tnone\tfalse\t"
                                + "0\t0\t0\t0\t100\t"
                                + killFields + "\t"
                                + dmgFields + "\t"
                                + devSeq + "\t" + devCmd + "\t"
                                + eventFields() + "\t"
                                + monsterFields;
                    }
                }

                send(socket, addr, port, move);
                if (update1a != null) { send(socket, addr, port, update1a); send(socket, addr, port, update1b); }
                if (update4 != null) send(socket, addr, port, update4);
            }
            catch (InterruptedException e)
            {
                return;
            }
            catch (Exception e)
            {
                if (running.get()) log("send error: " + e.getMessage());
            }
        }
    }

    private static void send(DatagramSocket socket, InetAddress addr, int port, String msg) throws Exception
    {
        byte[] bytes = msg.getBytes(StandardCharsets.UTF_8);
        socket.send(new DatagramPacket(bytes, bytes.length, addr, port));
    }

    private static void emitKill()
    {
        int seq = killSeq.incrementAndGet();
        synchronized (posLock)
        {
            killFields = seq + "\tnone\t" + px + "\t" + py + "\t" + pz;
        }
        log("kill event #" + seq + " at followed position");
    }

    private static void emitDamage(double amount)
    {
        int seq = dmgSeq.incrementAndGet();
        synchronized (posLock)
        {
            dmgFields = seq + "\tnone\t" + px + "\t" + py + "\t" + pz + "\t" + amount;
        }
        log("damage event #" + seq + " (" + amount + ") at followed position");
    }

    private static void scheduleAfter(int seconds, Runnable task)
    {
        Thread t = new Thread(() -> {
            try { Thread.sleep(seconds * 1000L); } catch (InterruptedException e) { return; }
            if (running.get()) task.run();
        });
        t.setDaemon(true);
        t.start();
    }

    private static void log(String msg)
    {
        System.out.println("[" + LocalTime.now().format(TS) + "] " + msg);
    }
}
