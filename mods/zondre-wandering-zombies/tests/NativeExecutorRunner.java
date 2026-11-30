import java.nio.file.*;
import se.krka.kahlua.j2se.J2SEPlatform;
import se.krka.kahlua.luaj.compiler.LuaCompiler;
import se.krka.kahlua.vm.*;

/** Actual PZ Kahlua; only engine objects/events are mocked. Never polyfill next. */
public class NativeExecutorRunner {
    public static void main(String[] args) throws Exception {
        Path root=Path.of("/repo");
        var platform=J2SEPlatform.getInstance();
        var env=platform.newEnvironment();
        var thread=new KahluaThread(platform,env);
        thread.debugOwnerThread=Thread.currentThread();
        if(env.rawget("next")!=null) throw new IllegalStateException("Expected unmodified Kahlua without next");
        if(args.length>0 && args[0].equals("--compile")) {
            int count=0;
            try(var files=Files.walk(root.resolve("mods"))) {
                for(var path:files.filter(p->p.toString().endsWith(".lua")&&!p.getFileName().toString().startsWith(".")).sorted().toList()) {
                    LuaCompiler.loadstring(Files.readString(path),path.toString(),env);
                    count++;
                }
            }
            System.out.println("COMPILED_LUA_FILES="+count);
            return;
        }
        env.rawset("loadTestFile",(JavaFunction)(frame,nArgs)->{
            try {
                Path path=root.resolve(frame.get(0).toString()).normalize();
                if(!path.startsWith(root)) throw new IllegalArgumentException("Outside repository");
                Object[] r=thread.pcall(LuaCompiler.loadstring(Files.readString(path),path.toString(),env),new Object[0]);
                if(!Boolean.TRUE.equals(r[0])) throw new RuntimeException(java.util.Arrays.toString(r));
                return r.length>1?frame.push(r[1]):0;
            } catch(Exception e) {throw new RuntimeException(e);}
        });
        String framework="local count=0\n"
            +"describe=function(_,fn) fn() end\n"
            +"it=function(name,fn) fn() count=count+1 print('PASS '..name) end\n"
            +"assert_eq=function(a,b) assert(a==b,'expected '..tostring(b)..', got '..tostring(a)) end\n"
            +"assert_true=function(a) assert(a==true,'expected true, got '..tostring(a)) end\n"
            +"assert_false=function(a) assert(not a,'expected falsy, got '..tostring(a)) end\n"
            +"loadTestFile('mods/zondre-wandering-zombies/tests/test_native_executor.lua')\n"
            +"NativeTestCount=count\n";
        Object[] r=thread.pcall(LuaCompiler.loadstring(framework,"native client regressions",env),new Object[0]);
        if(!Boolean.TRUE.equals(r[0])) throw new RuntimeException(java.util.Arrays.toString(r));
        System.out.println("NATIVE_CLIENT_TESTS_PASSED="+env.rawget("NativeTestCount"));
    }
}
