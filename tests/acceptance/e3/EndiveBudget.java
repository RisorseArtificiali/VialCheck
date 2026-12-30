import run.endive.wasm.Parser;
import run.endive.runtime.Instance;
import java.nio.file.Path;

public class EndiveBudget {
    public static void main(String[] args) {
        var instance = Instance.builder(Parser.parse(Path.of(args[0]))).build();
        var result = instance.export("vialcheck_budget_ok").apply(Long.parseLong(args[1]), Long.parseLong(args[2]));
        System.out.println(result[0]);
    }
}
