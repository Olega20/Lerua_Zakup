import com.olega20.leruavoicelab.VoiceNumbers;
import com.olega20.leruavoicelab.VoiceSession;
import java.util.List;
public class VoiceNumberTest {
  static int checks;
  static void eq(Object expected,Object actual){checks++;if(!expected.equals(actual))throw new AssertionError("Expected "+expected+", actual "+actual);}
  public static void main(String[] args) {
    eq("66",VoiceSession.calculate("22.000 × 3")); // prior silent decimal interpretation
    eq(List.of("22,000 × 3","22000 × 3"),VoiceNumbers.interpretations("22.000 × 3"));
    eq("66000",VoiceSession.calculate(VoiceNumbers.interpretations("22.000 × 3").get(1)));
    eq(List.of("0,273 × 28"),VoiceNumbers.interpretations("0.273 × 28"));
    eq(List.of("2,273","2273"),VoiceNumbers.interpretations("2.273"));
    eq(List.of("2,273"),VoiceNumbers.interpretations("2,273"));
    eq(List.of("22000000 × 3"),VoiceNumbers.interpretations("22.000.000 × 3"));
    eq(List.of("22000,5 × 3"),VoiceNumbers.interpretations("22.000,5 × 3"));
    eq(List.of("22000 × 3"),VoiceNumbers.interpretations("22 000 × 3"));
    eq(List.of("22000 × 3"),VoiceNumbers.interpretations("22\u202f000 × 3"));
    eq(List.of("22000 × 3"),VoiceNumbers.interpretations("22 тысячи × 3"));
    eq(List.of("22000 умножить на 3"),VoiceNumbers.interpretations("двадцать две тысячи умножить на 3"));
    eq(List.of("1000"),VoiceNumbers.interpretations("тысяча"));
    eq(List.of("22,000 ×","22000 ×"),VoiceNumbers.interpretations("22.000 ×"));
    eq(List.of("22.000.00 × 3"),VoiceNumbers.interpretations("22.000.00 × 3"));
    eq(List.of("0"),VoiceNumbers.interpretations("0"));
    eq(List.of("повтори"),VoiceNumbers.interpretations("повтори"));
    eq(List.of("22,000 × 3","22000 × 3"),VoiceNumbers.candidates(List.of("22.000 × 3","22 000 × 3","22,000 × 3")));
    eq(4,VoiceNumbers.interpretations("2.273 + 3.000").size());
    eq(16,VoiceNumbers.interpretations("1.001 + 2.002 + 3.003 + 4.004 + 5.005").size());
    eq("2.273",VoiceNumbers.manual("2.273"));
    eq("22.000 × 3",VoiceNumbers.manual("22.000 × 3"));
    eq("22000 × 3",VoiceNumbers.manual("22 000 × 3"));
    eq("22000",VoiceNumbers.manual("двадцать две тысячи"));
    eq("22000000",VoiceNumbers.manual("22.000.000"));
    List<String> screenshot=VoiceNumbers.interpretations("22.000 x 33");
    eq(List.of("22,000 x 33","22000 x 33"),screenshot);
    eq("726",VoiceSession.calculate(screenshot.get(0)));
    eq("726000",VoiceSession.calculate(screenshot.get(1)));
    for(String candidate:VoiceNumbers.interpretations("22.000 X"))eq(true,VoiceSession.calculate(candidate).startsWith("Ошибка"));
    eq("7,644",VoiceSession.calculate(VoiceNumbers.interpretations("0.273 × 28").get(0)));
    VoiceSession session=new VoiceSession();session.handle("склад А");
    String before=session.preview();List<String> choices=VoiceNumbers.interpretations("22.000");
    eq(before,session.preview()); // merely generating choices never mutates counts
    session.handle(choices.get(1));eq(true,session.preview().contains("Мука: 22000 кг"));
    session.handle(VoiceNumbers.interpretations("0").get(0));eq(true,session.preview().contains("Молоко: не внесено"));
    java.util.ArrayList<String> alternatives=new java.util.ArrayList<>();
    for(int i=0;i<30;i++)alternatives.add("2");alternatives.add("3");
    eq(List.of("2","3"),VoiceNumbers.candidates(alternatives)); // duplicate ASR results do not hide later ambiguity
    System.out.println(checks+" checks passed");
  }
}
