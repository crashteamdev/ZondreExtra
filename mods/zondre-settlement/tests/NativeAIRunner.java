import java.nio.file.*;
import se.krka.kahlua.j2se.J2SEPlatform;
import se.krka.kahlua.luaj.compiler.LuaCompiler;
import se.krka.kahlua.vm.*;

/** Uses the game's Kahlua, read-only sources, no running game or network. */
public class NativeAIRunner {
    public static void main(String[] args) throws Exception {
        Path root = Path.of("/repo");
        var platform = J2SEPlatform.getInstance();
        var env = platform.newEnvironment();
        var thread = new KahluaThread(platform, env);
        thread.debugOwnerThread = Thread.currentThread();
        int count = 0;
        try (var files = Files.walk(root.resolve("mods/zondre-settlement"))) {
            for (var path : files.filter(p -> p.toString().endsWith(".lua")).sorted().toList()) {
                LuaCompiler.loadstring(Files.readString(path), path.toString(), env);
                count++;
            }
        }
        System.out.println("COMPILED_SETTLEMENT_LUA_FILES=" + count);
        env.rawset("loadTestFile", (JavaFunction)(frame, nArgs) -> {
            try {
                Path path = root.resolve(frame.get(0).toString()).normalize();
                if (!path.startsWith(root)) throw new IllegalArgumentException("outside repository");
                var closure = LuaCompiler.loadstring(Files.readString(path), path.toString(), env);
                Object[] result = thread.pcall(closure, new Object[0]);
                if (!Boolean.TRUE.equals(result[0])) throw new RuntimeException(java.util.Arrays.toString(result));
                return 0;
            } catch (Exception e) { throw new RuntimeException(e); }
        });
        String framework = "local count=0\n"
            + "describe=function(_,fn) fn() end\n"
            + "it=function(name,fn) fn() count=count+1 print('PASS '..name) end\n"
            + "assert_eq=function(a,b) assert(a==b,'expected '..tostring(b)..', got '..tostring(a)) end\n"
            + "assert_true=function(a,msg) assert(a==true,msg or 'expected true') end\n"
            + "assert_false=function(a) assert(not a,'expected falsy') end\n"
            + "assert_nil=function(a) assert(a==nil,'expected nil') end\n"
            + "loadTestFile('mods/zondre-settlement/tests/test_ai_core.lua')\n"
            + "NativeTestCount=count\n";
        Object[] result = thread.pcall(LuaCompiler.loadstring(framework, "AI tests", env), new Object[0]);
        if (!Boolean.TRUE.equals(result[0])) throw new RuntimeException(java.util.Arrays.toString(result));
        System.out.println("NATIVE_AI_TESTS_PASSED=" + env.rawget("NativeTestCount"));
        String policy = "require=function() end; isClient=function() return false end\n"
            + "local clock=10; ZondreSettlement={} local ZS=ZondreSettlement\n"
            + "ZS.hours=function() return clock end\n"
            + "ZS.round=function(v) return math.floor(v+0.5) end\n"
            + "ZS.clamp=function(v,a,b) return math.max(a,math.min(b,v)) end\n"
            + "ZS.get=function() return true end\n"
            + "ZS.Ledger={settlement=function() return nil end}\n"
            + "ZS.Roles={skill={patrol='guard',builder='build',farmer='farm',medic='medic'}}\n"
            + "ZS.Skills={of=function(m,k) return 10 end}\n"
            + "local function copy(v) if type(v)~='table' then return v end local c={} for k,x in pairs(v) do c[k]=copy(x) end return c end ZS.copy=copy\n"
            + "loadTestFile('mods/zondre-settlement/Contents/mods/ZondreSettlement/42/media/lua/server/ZondreSettlement/ZS_SmartBoard.lua')\n"
            + "local B=ZS.SmartBoard local m={uid='a',sid='town',traits={courage=0,sociability=90,diligence=60},needs={rest=80}}\n"
            + "local task={kind='board_windows',key='window',fingerprint='same'}\n"
            + "for i=1,20 do B.remember(m,task,'failed','no_progress') end assert(#m.smartMemory==8)\n"
            + "assert(B.avoided(m,task)); clock=20; assert(not B.avoided(m,task)); NativePolicyChecks=2\n"
            + "local claimed={targets={{key='x'},{key='y'}}} assert(B.claim(m,claimed)); local other={uid='b',sid='town'} assert(not B.claim(other,claimed)); B.release(m); assert(B.claim(other,claimed)); NativePolicyChecks=NativePolicyChecks+1\n"
            + "local board={sid='another',counts={},offers={}} for _,role in ipairs({'builder','farmer','medic','patrol'}) do board.offers[#board.offers+1]={role=role,kind=role,priority=60,key=role,fingerprint='x',targets={}} end\n"
            + "local timid=B.offersFor(m,board); assert(timid.patrol==nil); m.traits.courage=100; local brave=B.offersFor(m,board); assert(brave.patrol~=nil); NativePolicyChecks=NativePolicyChecks+1\n";
        Object[] checked = thread.pcall(LuaCompiler.loadstring(policy, "native policy tests", env), new Object[0]);
        if (!Boolean.TRUE.equals(checked[0])) throw new RuntimeException(java.util.Arrays.toString(checked));
        System.out.println("NATIVE_POLICY_TESTS_PASSED=" + env.rawget("NativePolicyChecks"));
    }
}
