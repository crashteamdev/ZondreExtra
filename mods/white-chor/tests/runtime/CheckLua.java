import java.nio.file.*;
import se.krka.kahlua.j2se.J2SEPlatform;
import se.krka.kahlua.luaj.compiler.LuaCompiler;
import se.krka.kahlua.vm.*;
/** Executes addon tests with the Lua compiler shipped in the installed game. */
public class CheckLua {
    public static void main(String[] args) throws Exception {
        var platform = J2SEPlatform.getInstance();
        var env = platform.newEnvironment();
        var thread = new KahluaThread(platform, env);
        thread.debugOwnerThread = Thread.currentThread();
        for (String name : args) {
            var closure = LuaCompiler.loadstring(Files.readString(Path.of(name)), name, env);
            Object[] result = thread.pcall(closure, new Object[0]);
            if (!Boolean.TRUE.equals(result[0])) throw new RuntimeException(java.util.Arrays.toString(result));
            System.out.println("PASS " + name);
        }
    }
}
