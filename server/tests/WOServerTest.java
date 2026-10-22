import java.lang.reflect.Method;

/**
 * Lightweight regression tests for the server's pure helper functions.
 *
 * No test framework — plain asserts via a tiny harness, so it runs with just the
 * JDK. Uses reflection to reach the private static helpers without changing their
 * visibility in production code.
 *
 * Build + run (from repo root):
 *   javac -d server/tests server/src/WitcherServer.java server/src/ClientEndpoint.java server/src/PlayerSession.java server/src/UsernameReservation.java
 *   javac -cp server/tests -d server/tests server/tests/WOServerTest.java
 *   java  -cp server/tests WOServerTest
 *
 * (check-build.cmd does this for you.)
 */
public class WOServerTest
{
    private static int passed = 0;
    private static int failed = 0;

    public static void main(String[] args) throws Exception
    {
        testEscapeRoundTrip();
        testIsInteger();
        testIsUpdateOpcode();
        testNormalizeIp();

        System.out.println();
        System.out.println("WOServerTest: " + passed + " passed, " + failed + " failed");
        if (failed > 0) System.exit(1);
    }

    // escape/unescape must be exact inverses — the wire framing depends on it.
    private static void testEscapeRoundTrip() throws Exception
    {
        Method escape = m("escapeField", String.class);
        Method unescape = m("unescapeField", String.class);

        String[] cases = {
            "", "plain", "with\ttab", "with\nnewline", "with\\backslash",
            "mix\t\n\\end", "trailing\\", "Geralt of Rivia", "\\\\\\t\\n",
        };

        for (String c : cases)
        {
            String round = (String) unescape.invoke(null, (String) escape.invoke(null, c));
            check("escape round-trip: " + repr(c), c.equals(round));
        }
    }

    private static void testIsInteger() throws Exception
    {
        Method isInt = m("isInteger", String.class);
        check("isInteger 123", (boolean) isInt.invoke(null, "123"));
        check("isInteger -5", (boolean) isInt.invoke(null, "-5"));
        check("isInteger 0", (boolean) isInt.invoke(null, "0"));
        check("isInteger empty=false", !(boolean) isInt.invoke(null, ""));
        check("isInteger abc=false", !(boolean) isInt.invoke(null, "abc"));
        check("isInteger 1.5=false", !(boolean) isInt.invoke(null, "1.5"));
        check("isInteger 1a=false", !(boolean) isInt.invoke(null, "1a"));
    }

    private static void testIsUpdateOpcode() throws Exception
    {
        Method isOp = m("isUpdateOpcode", String.class);
        for (String op : new String[]{"MOVE","UPDATE1A","UPDATE1B","UPDATE2A","UPDATE2B","UPDATE3","UPDATE4"})
            check("isUpdateOpcode " + op, (boolean) isOp.invoke(null, op));
        check("isUpdateOpcode ERROR=false", !(boolean) isOp.invoke(null, "ERROR"));
        check("isUpdateOpcode dbg=false", !(boolean) isOp.invoke(null, "dbg"));
    }

    private static void testNormalizeIp() throws Exception
    {
        Method norm = m("normalizeIp", String.class);
        // IPv4-mapped IPv6 loopback should normalize to a stable form; just assert
        // it does not throw and returns non-null for common inputs.
        check("normalizeIp 127.0.0.1", norm.invoke(null, "127.0.0.1") != null);
        check("normalizeIp ::1", norm.invoke(null, "::1") != null);
    }

    // --- harness ---

    private static Method m(String name, Class<?>... args) throws Exception
    {
        Method method = WitcherServer.class.getDeclaredMethod(name, args);
        method.setAccessible(true);
        return method;
    }

    private static void check(String label, boolean cond)
    {
        if (cond) { passed++; System.out.println("  ok   " + label); }
        else      { failed++; System.out.println("  FAIL " + label); }
    }

    private static String repr(String s)
    {
        return "\"" + s.replace("\\", "\\\\").replace("\t", "\\t").replace("\n", "\\n") + "\"";
    }
}
