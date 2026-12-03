import java.nio.file.*;
import zombie.core.znet.SteamWorkshopItem;
import zombie.scripting.ScriptParser;
import zombie.ZomboidFileSystem;
public class CheckPackage {
    public static void main(String[] args) throws Exception {
        Path root = Path.of(args[0]);
        ZomboidFileSystem.instance.base.set(root.toFile());
        Path cache = args.length > 1 ? Path.of(args[1]) : Files.createTempDirectory("white-chor-package-");
        ZomboidFileSystem.instance.setCacheDir(cache.toString());
        var item = new SteamWorkshopItem(root.toString());
        if (!item.readWorkshopTxt()) throw new IllegalStateException("Invalid workshop.txt");
        if (!"3812237939".equals(item.getID())) throw new IllegalStateException("Must update the existing Workshop item");
        if (item.getVisibilityInteger() != 3) throw new IllegalStateException("Must be unlisted");
        var script = Files.readString(root.resolve("Contents/mods/WhiteChor/42/media/scripts/WhiteChorItems.txt"));
        var parsed = ScriptParser.parse(ScriptParser.stripComments(script));
        if (parsed.children.size() != 1 || parsed.children.get(0).children.size() != 1)
            throw new IllegalStateException("Invalid item script structure");
        var sandbox = Files.readString(root.resolve("Contents/mods/WhiteChor/42/media/sandbox-options.txt"));
        var options = ScriptParser.parse(ScriptParser.stripComments(sandbox));
        if (options.children.size() != 9) throw new IllegalStateException("Expected 9 sandbox options, got " + options.children.size());
        for (var lang : new String[] {"RU", "EN"}) {
            var text = Files.readString(root.resolve("Contents/mods/WhiteChor/42/media/lua/shared/Translate/" + lang + "/Sandbox.json"));
            for (var option : options.children)
                if (!text.contains("\"Sandbox_" + option.id.replace('.', '_') + "\""))
                    throw new IllegalStateException(lang + " translation missing for " + option.id);
        }
        var contentsError = item.validateContents();
        if (contentsError != null) throw new IllegalStateException(contentsError);
        System.out.println("PASS native Workshop package validation + item parser; Unlisted confirmed");
    }
}
