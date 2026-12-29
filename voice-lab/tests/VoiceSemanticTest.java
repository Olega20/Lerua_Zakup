import com.olega20.leruavoicelab.VoiceSemantic;
import com.olega20.leruavoicelab.VoiceSession;
import java.util.List;
public class VoiceSemanticTest {
  static int checks;
  static void eq(Object expected,Object actual){checks++;if(!expected.equals(actual))throw new AssertionError("Expected "+expected+", actual "+actual);}
  static void truth(boolean b){eq(true,b);}
  public static void main(String[] args) {
    VoiceSession s=new VoiceSession(); String own=s.prompt(), before=s.preview();
    eq(List.of(),VoiceSemantic.candidates(s,false,List.of(own),own));
    eq(1,VoiceSemantic.candidates(s,false,List.of("склад А. "+own,"учебный склад а","склад a"),own).size());
    eq(2,VoiceSemantic.candidates(s,false,List.of("склад А","склад Б"),own).size());
    eq(1,VoiceSemantic.candidates(s,false,List.of("инвентаризация склад а Инвентаризация. Выберите учебный склад А или Б. Режим можно выбрать командами: закупка, инвентаризация.","склад а"),own).size());
    eq(2,VoiceSemantic.candidates(s,false,List.of("инвентаризация склад а "+own,"склад Б"),own).size());
    eq(List.of(),VoiceSemantic.candidates(s,false,List.of("посторонний шум склад а "+own),own));
    eq(List.of(),VoiceSemantic.candidates(s,false,List.of("неизвестно","склад в"),own));
    eq(before,s.preview());eq("warehouse",s.stage());
    eq(2,VoiceSemantic.candidates(s,false,List.of("закупка склад а","инвентаризация склад а"),own).size());
    eq(List.of(),VoiceSemantic.candidates(s,false,List.of("склад а "+own+" постороннее"),own));
    s.handle("склад а"); own=s.prompt();before=s.preview();
    eq(1,VoiceSemantic.candidates(s,false,List.of("полтора","1,5", "1.5 кг. "+own),own).size());
    eq(2,VoiceSemantic.candidates(s,false,List.of("22.000"),own).size());
    eq(List.of(),VoiceSemantic.candidates(s,false,List.of("2, "+own),own));
    eq(1,VoiceSemantic.candidates(s,false,List.of("МУКА. "+own.toUpperCase(java.util.Locale.ROOT)),own).size());
    eq(2,VoiceSemantic.candidates(s,false,List.of("молоко","яйца"),own).size());
    eq(1,VoiceSemantic.candidates(s,false,List.of("мука","пшеничная мука"),own).size());
    eq(List.of(),VoiceSemantic.candidates(s,false,List.of("ноль","0","-2","мукка"),own));
    eq(before,s.preview());eq("count",s.stage());
    eq(1,VoiceSemantic.candidates(s,true,List.of("2 × 3","2 умножить на 3","2.0 x 3"),null).size());
    eq(2,VoiceSemantic.candidates(s,true,List.of("2 × 3","3 + 3"),null).size());
    eq(2,VoiceSemantic.candidates(s,true,List.of("22.000 x 33"),null).size());
    eq(List.of(),VoiceSemantic.candidates(s,true,List.of("22.000 X","пять"),null));
    s.handle("2");s.handle("мука");eq(List.of(),VoiceSemantic.candidates(s,false,List.of("3"),s.prompt()));
    eq(1,VoiceSemantic.candidates(s,false,List.of("исправить 3"),s.prompt()).size());
    s.handle("пауза");eq(List.of(),VoiceSemantic.candidates(s,false,List.of("3","молоко"),s.prompt()));
    eq(1,VoiceSemantic.candidates(s,false,List.of("продолжай","продолжить"),s.prompt()).size());
    System.out.println(checks+" checks passed");
  }
}
