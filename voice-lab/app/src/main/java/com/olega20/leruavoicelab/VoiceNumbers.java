package com.olega20.leruavoicelab;

import java.util.ArrayList;
import java.util.Collections;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Locale;
import java.util.Set;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/** ASR-only normalization. Manual numbers deliberately bypass this class. */
public final class VoiceNumbers {
    private VoiceNumbers() {}
    private static final int LIMIT = 16;
    private static final Pattern NUMBER = Pattern.compile(
        "(?<![\\d.,])(?:\\d+(?:[ \\u00a0\\u202f]\\d{3})+(?:[.,]\\d+)?|\\d+(?:[.,]\\d+)*)(?![\\d.,])");
    private static final String WORD = "(?:ноль|один|одна|одно|два|две|три|четыре|пять|шесть|семь|восемь|девять|десять|одиннадцать|двенадцать|тринадцать|четырнадцать|пятнадцать|шестнадцать|семнадцать|восемнадцать|девятнадцать|двадцать|тридцать|сорок|пятьдесят|шестьдесят|семьдесят|восемьдесят|девяносто|сто|двести|триста|четыреста|пятьсот|шестьсот|семьсот|восемьсот|девятьсот)";
    private static final Pattern THOUSAND = Pattern.compile(
        "(?<![\\p{L}\\d.,])(?:(\\d+|"+WORD+"(?:[ \\u00a0\\u202f]+"+WORD+"){0,2})[ \\u00a0\\u202f]+)?(тысяча|тысячи|тысяч)(?![\\p{L}\\d])",
        Pattern.CASE_INSENSITIVE|Pattern.UNICODE_CASE);

    public static List<String> interpretations(String text) {
        if (text == null) return Collections.emptyList();
        if (text.length() > 4096) return Collections.singletonList(text);
        String input = explicitThousands(text);
        Matcher matcher = NUMBER.matcher(input);
        List<String> prefixes = new ArrayList<>(); prefixes.add("");
        int last=0;
        while(matcher.find()) {
            String between=input.substring(last,matcher.start());
            List<String> variants=numberVariants(matcher.group());
            List<String> next=new ArrayList<>();
            for(String prefix:prefixes) for(String variant:variants) {
                if(next.size()>=LIMIT) break;
                next.add(prefix+between+variant);
            }
            prefixes=next;last=matcher.end();
        }
        String suffix=input.substring(last);
        List<String> result=new ArrayList<>();
        for(String prefix:prefixes) result.add(prefix+suffix);
        return Collections.unmodifiableList(new ArrayList<>(new LinkedHashSet<>(result)));
    }

    /** Typed dot is an explicit decimal; only unambiguous groups/words change. */
    public static String manual(String text) {
        if(text==null || text.length()>4096)return text;
        String input=explicitThousands(text);
        Matcher matcher=NUMBER.matcher(input);StringBuffer out=new StringBuffer();
        while(matcher.find()) {
            String raw=matcher.group();
            String value=raw.matches("\\d+\\.\\d+")?raw:numberVariants(raw).get(0);
            matcher.appendReplacement(out,Matcher.quoteReplacement(value));
        }
        matcher.appendTail(out);return out.toString();
    }

    public static List<String> candidates(List<String> alternatives) {
        if(alternatives==null)return Collections.emptyList();
        Set<String> result=new LinkedHashSet<>();
        for(String alternative:alternatives) {
            if(result.size()>=LIMIT)break;
            if(alternative==null || alternative.trim().isEmpty())continue;
            for(String variant:interpretations(alternative)) {
                if(result.size()>=LIMIT)break;
                result.add(variant);
            }
        }
        return Collections.unmodifiableList(new ArrayList<>(result));
    }

    private static List<String> numberVariants(String number) {
        if(number.matches("[1-9]\\d{0,2}\\.\\d{3}")) {
            List<String> variants=new ArrayList<>();
            variants.add(number.replace('.',','));variants.add(number.replace(".",""));return variants;
        }
        if(number.matches("[1-9]\\d{0,2}(?:\\.\\d{3}){2,}(?:,\\d+)?") ||
            number.matches("[1-9]\\d{0,2}\\.\\d{3},\\d+"))
            return Collections.singletonList(number.replace(".",""));
        if(number.matches("[1-9]\\d{0,2}(?:[ \\u00a0\\u202f]\\d{3})+(?:[.,]\\d+)?"))
            return Collections.singletonList(number.replaceAll("[ \\u00a0\\u202f]","").replace('.',','));
        if(number.matches("\\d+\\.\\d+")) return Collections.singletonList(number.replace('.',','));
        return Collections.singletonList(number); // malformed or explicit comma remains unchanged
    }

    private static String explicitThousands(String text) {
        Matcher matcher=THOUSAND.matcher(text);StringBuffer out=new StringBuffer();
        while(matcher.find()) {
            String count=matcher.group(1);String replacement=matcher.group();
            if(count==null) {
                // Bare plural forms have no quantity. Singular means one thousand.
                if(matcher.group(2).equalsIgnoreCase("тысяча")) replacement="1000";
            } else if(count.matches("[0-9]+") && count.length()<=30) {
                replacement=new java.math.BigInteger(count).multiply(java.math.BigInteger.valueOf(1000)).toString();
            } else {
                Integer n=spokenInteger(count);
                if(n!=null && n>0)replacement=String.valueOf(n*1000);
            }
            matcher.appendReplacement(out,Matcher.quoteReplacement(replacement));
        }
        matcher.appendTail(out);return out.toString();
    }

    private static Integer spokenInteger(String text) {
        String[] small={"ноль","один","два","три","четыре","пять","шесть","семь","восемь","девять","десять","одиннадцать","двенадцать","тринадцать","четырнадцать","пятнадцать","шестнадцать","семнадцать","восемнадцать","девятнадцать"};
        String[] tens={"","","двадцать","тридцать","сорок","пятьдесят","шестьдесят","семьдесят","восемьдесят","девяносто"};
        String[] hundreds={"","сто","двести","триста","четыреста","пятьсот","шестьсот","семьсот","восемьсот","девятьсот"};
        int sum=0,previous=1000;
        for(String token:text.toLowerCase(Locale.ROOT).split("[ \\u00a0\\u202f]+")) {
            if(token.equals("одна")||token.equals("одно"))token="один";
            if(token.equals("две"))token="два";
            int value=-1,rank=0;
            for(int i=1;i<hundreds.length;i++) if(token.equals(hundreds[i])){value=100*i;rank=100;}
            for(int i=2;i<tens.length;i++) if(token.equals(tens[i])){value=10*i;rank=10;}
            for(int i=1;i<small.length;i++) if(token.equals(small[i])){value=i;rank=i>=10?10:1;}
            if(value<1||rank>=previous||(previous==10&&sum%100>=10&&sum%100<20))return null;
            previous=rank;sum+=value;
        }
        return sum;
    }
}
