import java.nio.file.*;
import se.krka.kahlua.j2se.J2SEPlatform;
import se.krka.kahlua.luaj.compiler.LuaCompiler;
import se.krka.kahlua.vm.*;

/** Native PZ Kahlua, mocked engine only; run exclusively in the bounded container. */
public class NativeMutantsRunner {
    public static void main(String[] args) throws Exception {
        Path root = Path.of("/repo");
        var platform = J2SEPlatform.getInstance();
        var env = platform.newEnvironment();
        var thread = new KahluaThread(platform, env);
        thread.debugOwnerThread = Thread.currentThread();
        if (env.rawget("next") != null) throw new IllegalStateException("Expected native Kahlua without next");
        if (args.length > 0 && args[0].equals("--compile")) {
            int count = 0;
            try (var files = Files.walk(root.resolve("mods/zondre-the-mutants"))) {
                for (var path : files.filter(p -> p.toString().endsWith(".lua")).sorted().toList()) {
                    LuaCompiler.loadstring(Files.readString(path), path.toString(), env);
                    count++;
                }
            }
            System.out.println("COMPILED_LUA_FILES=" + count);
            return;
        }
        env.rawset("loadTestFile", (JavaFunction)(frame, nArgs) -> {
            try {
                Path path = root.resolve(frame.get(0).toString()).normalize();
                if (!path.startsWith(root)) throw new IllegalArgumentException("outside test repository");
                String append = nArgs > 1 && frame.get(1) != null ? frame.get(1).toString() : "";
                var closure = LuaCompiler.loadstring(Files.readString(path) + "\n" + append, path.toString(), env);
                Object[] result = thread.pcall(closure, new Object[0]);
                if (!Boolean.TRUE.equals(result[0])) throw new RuntimeException(java.util.Arrays.toString(result));
                return result.length > 1 ? frame.push(result[1]) : 0;
            } catch (Exception e) { throw new RuntimeException(e); }
        });
        String framework = "local count=0\n"
            + "describe=function(_,fn) fn() end\n"
            + "it=function(name,fn) fn() count=count+1 print('PASS '..name) end\n"
            + "assert_eq=function(a,b) assert(a==b,'expected '..tostring(b)..', got '..tostring(a)) end\n"
            + "assert_true=function(a) assert(a==true,'expected true, got '..tostring(a)) end\n"
            + "assert_false=function(a) assert(not a,'expected falsy, got '..tostring(a)) end\n"
            + "assert_nil=function(a) assert(a==nil,'expected nil, got '..tostring(a)) end\n"
            + "assert_gt=function(a,b) assert(a>b,'expected greater') end\n"
            + "loadTestFile('mods/zondre-the-mutants/tests/test_compat.lua','')\n"
            + "NativeTestCount=count\n";
        Object[] result = thread.pcall(LuaCompiler.loadstring(framework, "test framework", env), new Object[0]);
        if (!Boolean.TRUE.equals(result[0])) throw new RuntimeException(java.util.Arrays.toString(result));
        System.out.println("NATIVE_TESTS_PASSED=" + env.rawget("NativeTestCount"));
    }
}
