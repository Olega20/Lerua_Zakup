package com.olega20.leruavoicelab;

import java.math.BigDecimal;
import java.util.Locale;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/** Offline training scenario. No persistence, permissions, networking or real data. */
public final class VoiceSession {
    private static final String[] PRODUCTS = {"Мука", "Молоко", "Яйцо"};
    private static final String[][] ALIASES = {{"мука", "пшеничная мука"}, {"молоко"}, {"яйцо", "яйца"}};
    private static final String[] UNITS = {"кг", "л", "шт"};
    private final BigDecimal[] quantities = new BigDecimal[PRODUCTS.length];
    private String warehouse;
    private int index;
    private String stage = "warehouse";
    private String mode = "Инвентаризация";
    private String previousStage = "count";

    // Semantic preview runs the exact existing command logic on an isolated copy.
    VoiceSession semanticCopy() {
        VoiceSession copy=new VoiceSession();
        System.arraycopy(quantities,0,copy.quantities,0,quantities.length);
        copy.warehouse=warehouse;copy.index=index;copy.stage=stage;copy.mode=mode;copy.previousStage=previousStage;
        return copy;
    }
    String semanticKey() {
        StringBuilder key=new StringBuilder(stage).append('|').append(mode).append('|').append(warehouse).append('|').append(index).append('|').append(previousStage);
        for(BigDecimal q:quantities)key.append('|').append(q==null?"null":format(q));
        return key.toString();
    }
    // Some legal commands are no-ops in a particular state. Recognize only
    // exact grammar, never treat a generic prompt returned to noise as success.
    String semanticNoop(String input,String response) {
        String s=norm(input);
        if(s.equals("повтори")||s.equals("повторить"))return "repeat";
        if(s.equals("пауза")||s.equals("остановись"))return "pause";
        if(s.equals("сброс"))return "reset";
        if(stage.equals("warehouse")&&(s.equals("закупка")||s.equals("инвентаризация")))return "mode:"+s;
        if(stage.equals("preview")&&(s.equals("завершить")||s.equals("закончить")||s.equals("итог")))return "preview";
        if(stage.equals("count")) {
            if(s.equals("назад")||s.equals("предыдущий"))return "back";
            if(s.startsWith("выбрать ")) s=s.substring(8).trim();
            for(int i=0;i<ALIASES.length;i++)for(String alias:ALIASES[i])if(s.equals(alias))return "product:"+i;
            if(response.startsWith("Записано:"))return "correct:"+semanticKey();
        }
        return null;
    }
    public String stage() { return stage; }
    public String mode() { return mode; }
    public String prompt() {
        switch (stage) {
            case "warehouse": return mode + ". Выберите учебный склад А или Б. Режим можно выбрать командами: закупка, инвентаризация.";
            case "paused": return "Пауза. Скажите «продолжить», чтобы вернуться.";
            case "preview": return "Предварительный итог. Данные не отправляются. Скажите «назад», чтобы продолжить подсчёт.";
            default: return "Товар: " + PRODUCTS[index] + ", " + UNITS[index] + ". Назовите " + (mode.equals("Закупка") ? "количество к закупке." : "фактическое количество.");
        }
    }
    public String preview() {
        StringBuilder text = new StringBuilder("Учебный режим — ").append(mode).append(": ").append(warehouse == null ? "склад не выбран" : warehouse);
        for (int i=0;i<PRODUCTS.length;i++) {
            text.append("\n").append(PRODUCTS[i]).append(": ");
            if (quantities[i] == null) text.append("не внесено");
            else text.append(format(quantities[i])).append(" ").append(UNITS[i]);
        }
        return text.append("\nНичего не отправлено.").toString();
    }
    public String handle(String input) {
        String s = norm(input);
        if (s.isEmpty()) return prompt();
        if (s.equals("сброс")) {
            java.util.Arrays.fill(quantities,null); warehouse=null; index=0; stage="warehouse"; previousStage="count"; mode="Инвентаризация";
            return prompt();
        }
        if (s.equals("закупка") || s.equals("инвентаризация")) {
            if (!stage.equals("warehouse")) return "Для смены режима сначала выполните явный сброс. " + prompt();
            mode = s.equals("закупка") ? "Закупка" : "Инвентаризация";
            return prompt();
        }
        if (s.equals("повтори") || s.equals("повторить")) return prompt();
        if (s.equals("пауза") || s.equals("остановись")) {
            if (!stage.equals("paused")) { previousStage = stage; stage = "paused"; }
            return prompt();
        }
        if (stage.equals("paused")) {
            if (s.equals("продолжить") || s.equals("продолжай")) stage = previousStage;
            return prompt();
        }
        if (stage.equals("warehouse")) {
            Matcher selected = Pattern.compile("^(?:(?:открой(?:те)?\\s+)?(инвентаризаци[яю]|закупк[ау])\\s+)?(?:выбрать\\s+)?(?:(?:учебный\\s+)?склад\\s+)?([аaбb])$").matcher(s);
            if (!selected.matches()) return "Склад не найден. " + prompt();
            String letter=selected.group(2);
            warehouse=(letter.equals("а")||letter.equals("a"))?"Учебный склад А":"Учебный склад Б";
            String operation=selected.group(1);
            if(operation!=null) mode=operation.startsWith("закуп")?"Закупка":"Инвентаризация";
            stage = "count"; index = 0;
            return prompt();
        }
        if (s.equals("завершить") || s.equals("закончить") || s.equals("итог")) {
            stage = "preview"; return preview();
        }
        if (stage.equals("preview")) {
            if (s.equals("назад") || s.equals("продолжить")) { stage = "count"; return prompt(); }
            return preview();
        }
        if (s.equals("вперед") || s.equals("далее") || s.equals("следующий") || s.equals("пропустить")) return advance();
        if (s.equals("назад") || s.equals("предыдущий")) { if(index>0) index--; return prompt(); }
        if (s.startsWith("выбрать ")) s = s.substring(8).trim();
        for (int i=0;i<ALIASES.length;i++) for (String alias:ALIASES[i]) if(s.equals(alias)) {index=i;return prompt();}
        boolean correction = s.startsWith("исправить ");
        if (correction) s = s.substring(10).trim();
        // Explicit current unit is optional; another unit must not be inferred.
        String[][] spokenUnits = {{"кг", "килограмм", "килограмма", "килограммов"}, {"л", "литр", "литра", "литров"}, {"шт", "штука", "штуки", "штук"}};
        for (String unit : spokenUnits[index]) {
            String suffix = " " + unit;
            if (s.endsWith(suffix)) { s = s.substring(0,s.length()-suffix.length()).trim(); break; }
        }
        BigDecimal value = number(s);
        if (value==null || value.signum()<=0 || (index==2 && value.stripTrailingZeros().scale()>0)) {
            String suggestion = candidate(s);
            return "Количество не подтверждено. " + (suggestion==null?"":"Возможно, товар «"+suggestion+"». Назовите точное название. ") + "Введите положительное число" + (index==2?" целыми штуками":"") + ". " + prompt();
        }
        if (quantities[index] != null && !correction) return "Количество уже внесено. Скажите «исправить " + format(value) + "» для явной замены. " + prompt();
        quantities[index]=value;
        String accepted="Записано: "+PRODUCTS[index]+" "+format(value)+" "+UNITS[index]+". ";
        return accepted+(correction?prompt():advance());
    }
    // Suggest only letter-only near-name variants. Numeric model/size/percentage
    // attributes are never removed or guessed; suggestions never select an item.
    private static String candidate(String input) {
        if (!input.matches("[а-яa-z ]{3,60}")) return null;
        int found=-1;
        for (int i=0;i<ALIASES.length;i++) for (String alias:ALIASES[i]) {
            if (!alias.matches("[а-яa-z ]{3,60}")) continue;
            if (distance(input,alias)<=1) { if(found>=0 && found!=i) return null; found=i; }
        }
        return found<0?null:PRODUCTS[found];
    }
    private static int distance(String a,String b) {
        int[] row=new int[b.length()+1]; for(int j=0;j<row.length;j++)row[j]=j;
        for(int i=1;i<=a.length();i++){int diagonal=row[0];row[0]=i;for(int j=1;j<=b.length();j++){int old=row[j];row[j]=Math.min(Math.min(row[j]+1,row[j-1]+1),diagonal+(a.charAt(i-1)==b.charAt(j-1)?0:1));diagonal=old;}}
        return row[b.length()];
    }
    private String advance() { if (index+1<PRODUCTS.length) { index++;return prompt(); } stage="preview";return preview(); }
    private static String norm(String input) { return input==null?"":input.toLowerCase(Locale.ROOT).replace('ё','е').trim().replaceAll("\\s+"," "); }
    private static BigDecimal number(String s) {
        if (s.matches("[0-9]+(?:[.,][0-9]+)?")) return s.length()>40?null:new BigDecimal(s.replace(',','.'));
        if(s.equals("полтора")||s.equals("полторы")) return new BigDecimal("1.5");
        if(s.equals("пол")||s.equals("половина")) return new BigDecimal("0.5");
        boolean half=s.endsWith(" с половиной"); if(half)s=s.substring(0,s.length()-12).trim();
        String[] small={"ноль","один","два","три","четыре","пять","шесть","семь","восемь","девять","десять","одиннадцать","двенадцать","тринадцать","четырнадцать","пятнадцать","шестнадцать","семнадцать","восемнадцать","девятнадцать"};
        String[] tens={"","","двадцать","тридцать","сорок","пятьдесят","шестьдесят","семьдесят","восемьдесят","девяносто"};
        String[] hundreds={"","сто","двести","триста","четыреста","пятьсот","шестьсот","семьсот","восемьсот","девятьсот"};
        int sum=0, previous=1000;
        for(String word:s.split(" ")) {
            if(word.equals("одна")||word.equals("одно"))word="один"; if(word.equals("две"))word="два";
            int n=-1, rank=0;
            for(int i=1;i<hundreds.length;i++)if(word.equals(hundreds[i])){n=i*100;rank=100;}
            for(int i=2;i<tens.length;i++)if(word.equals(tens[i])){n=i*10;rank=10;}
            for(int i=0;i<small.length;i++)if(word.equals(small[i])){n=i;rank=i>=10?10:1;}
            if(n<0||rank>=previous||(n==0&&sum!=0))return null;
            previous=rank;sum+=n;
        }
        return BigDecimal.valueOf(sum).add(half?new BigDecimal("0.5"):BigDecimal.ZERO);
    }
    private static String format(BigDecimal n){return n.stripTrailingZeros().toPlainString().replace('.',',');}
    // Grammar is restricted to exactly two numeric operands and one explicit operator.
    // Prefix subtraction "вычесть A из B" is intentionally B-A.
    private static final String NUM = "([+-]?[0-9]+(?:[.,][0-9]+)?)";
    private static String infix(String s, String words, String operator) {
        return s.replaceFirst("^" + NUM + "\\s+(?:" + words + ")\\s+" + NUM + "$", "$1" + operator + "$2");
    }
    private static String prefix(String s, String verb, String link, String operator, boolean reverse) {
        return s.replaceFirst("^(?:" + verb + ")\\s+" + NUM + "\\s+(?:" + link + ")\\s+" + NUM + "$", reverse ? "$2" + operator + "$1" : "$1" + operator + "$2");
    }
    private static String calculatorSyntax(String input) {
        String s=norm(input);
        if (s.length()>90) return "";
        s=s.replace('×','*').replace('÷','/').replace('−','-');
        s=s.replaceFirst("^" + NUM + "\\s*[xх]\\s*" + NUM + "$", "$1*$2");
        s=infix(s,"(?:умножить|умножыть|помножить|перемножить) на","*");
        s=infix(s,"(?:поделить|разделить) на","/");
        s=infix(s,"убавить(?: на)?|вычесть|минус","-");
        s=infix(s,"прибавить|сложить(?: с)?|плюс","+");
        s=prefix(s,"умножение|умножить|умножыть|помножить|перемножить","на","*",false);
        s=prefix(s,"перемножить","и","*",false);
        s=prefix(s,"деление|поделить|разделить","на","/",false);
        s=prefix(s,"убавить","на","-",false);
        s=prefix(s,"вычесть","из","-",true);
        s=prefix(s,"прибавить","к","+",false);
        s=prefix(s,"сложить","и|с","+",false);
        return s;
    }
    static String canonicalCalculator(String input) {
        String s=calculatorSyntax(input);
        Matcher m=Pattern.compile("^" + NUM + "\\s*([+*/-])\\s*" + NUM + "$").matcher(s);
        if(!m.matches())return null;
        return format(new BigDecimal(m.group(1).replace(',','.')))+m.group(2)+format(new BigDecimal(m.group(3).replace(',','.')));
    }
    public static String calculate(String input) {
        String s=calculatorSyntax(input);
        Matcher m=Pattern.compile("^" + NUM + "\\s*([+*/-])\\s*" + NUM + "$").matcher(s);
        if(!m.matches()) return "Ошибка: введите одно действие с двумя числами.";
        try {
            BigDecimal a=new BigDecimal(m.group(1).replace(',','.')),b=new BigDecimal(m.group(3).replace(',','.')),r;
            switch(m.group(2)){case "+":r=a.add(b);break;case "-":r=a.subtract(b);break;case "*":r=a.multiply(b);break;default:if(b.signum()==0)return "Ошибка: деление на ноль."; try{r=a.divide(b);}catch(ArithmeticException e){return "Ошибка: результат деления не является точной конечной десятичной дробью.";}}
            return format(r);
        } catch (NumberFormatException e) {return "Ошибка: некорректное число.";}
    }
}
