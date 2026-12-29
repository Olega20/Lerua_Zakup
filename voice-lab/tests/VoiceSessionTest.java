import com.olega20.leruavoicelab.VoiceSession;
public class VoiceSessionTest {
  static void check(boolean ok,String name){if(!ok) throw new AssertionError(name);}
  public static void main(String[] args) {
    VoiceSession s=new VoiceSession();
    check(s.stage().equals("warehouse"),"initial warehouse");
    s.handle("Учебный склад А"); check(s.stage().equals("count"),"warehouse selection");
    check(s.prompt().contains("Мука"),"first item");
    s.handle("два с половиной"); check(s.preview().contains("2,5"),"count");
    s.handle("пауза"); check(s.stage().equals("paused"),"pause");
    s.handle("4"); check(!s.preview().contains("4 кг"),"pause no mutation");
    s.handle("продолжить"); s.handle("пропустить"); check(s.preview().contains("не внесено"),"skip no zero");
    s.handle("назад"); s.handle("исправить 3"); check(s.preview().contains("3"),"correct");
    s.handle("завершить"); check(s.stage().equals("preview"),"preview");
    check(VoiceSession.calculate("0,273 умножить на 28").equals("7,644"),"decimal multiplication");
    check(VoiceSession.calculate("1,2+0,3").equals("1,5"),"decimal addition");
    check(VoiceSession.calculate("1 / 0").startsWith("Ошибка"),"zero division");
    check(VoiceSession.calculate("1+2+3").startsWith("Ошибка"),"invalid expression");
    VoiceSession t=new VoiceSession();
    t.handle("склад Б"); t.handle("двадцать пятнадцать"); check(t.preview().contains("Мука: не внесено"),"invalid spoken number");
    t.handle("пшеничная мука"); t.handle("два килограмма"); check(t.preview().contains("Мука: 2 кг"),"spoken unit");
    t.handle("яйца"); t.handle("1,5"); check(t.preview().contains("Яйцо: не внесено"),"fractional pieces held");
    t.handle("0"); check(t.preview().contains("Яйцо: не внесено"),"zero held");
    check(VoiceSession.calculate("12 ÷ 4").equals("3"),"exact division");
    check(VoiceSession.calculate("1 ÷ 3").startsWith("Ошибка"),"nonterminating exact decimal held");
    VoiceSession u=new VoiceSession(); u.handle("закупка"); check(u.mode().equals("Закупка"),"purchase mode");
    u.handle("склад А"); u.handle("мука"); u.handle("2"); u.handle("мука");
    check(u.handle("5").contains("исправить"),"overwrite explicit instruction");
    check(u.preview().contains("Мука: 2 кг"),"preserve prior quantity");
    u.handle("исправить 5"); check(u.preview().contains("Мука: 5 кг"),"explicit correction");
    u.handle("исправить 0"); check(u.preview().contains("Мука: 5 кг"),"zero correction held");
    check(u.handle("мукка").contains("Возможно, товар «Мука»"),"near only suggested");
    check(u.handle("мука 33").contains("не подтверждено"),"protected quantity/name variant not inferred");
    u.handle("инвентаризация"); check(u.mode().equals("Закупка"),"mode switch without reset blocked");
    u.handle("сброс"); u.handle("инвентаризация"); check(u.mode().equals("Инвентаризация"),"explicit reset mode");
    check(u.preview().contains("Мука: не внесено"),"reset clears synthetic data");
    System.out.println("28 checks passed");
  }
}
