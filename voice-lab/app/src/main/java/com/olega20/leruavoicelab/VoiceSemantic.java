package com.olega20.leruavoicelab;

import java.util.ArrayList;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/** Read-only semantic ASR preview. Only an externally selected meaning is applied. */
public final class VoiceSemantic {
    private VoiceSemantic() {}
    private static final Pattern WORD=Pattern.compile("[\\p{L}\\p{N}]+");
    private static final int LIMIT=16;
    private static String norm(String text) {return text.toLowerCase(Locale.ROOT).replace('ё','е').trim().replaceAll("\\s+"," ");}
    private static final class Token {
        final String word; final int start;
        Token(String word,int start){this.word=word;this.start=start;}
    }
    private static List<Token> tokens(String text) {
        List<Token> result=new ArrayList<>();Matcher m=WORD.matcher(text);
        while(m.find())result.add(new Token(norm(m.group()),m.start()));
        return result;
    }
    private static String removeOwnSuffix(String raw,String own) {
        if(own==null||own.trim().isEmpty())return raw;
        List<Token> expected=tokens(own), observed=tokens(raw);
        if(expected.isEmpty()||expected.size()>observed.size())return raw;
        int offset=observed.size()-expected.size();
        for(int i=0;i<expected.size();i++)if(!expected.get(i).word.equals(observed.get(offset+i).word))return raw;
        // Exact token suffix only. Keep the actual prefix, including numerical
        // decimal punctuation and operators. Strip ordinary boundary delimiters.
        String prefix=raw.substring(0,observed.get(offset).start).trim();
        if(offset==0)return "";
        return prefix.replaceFirst("(?<=\\p{L})[,;:!?]+$","").trim();
    }
    private static String clean(String raw) {
        // ASR ends spoken words with sentence punctuation. A trailing numeric
        // comma/dot is not removed: it may be an unfinished decimal operand.
        return norm(raw).replaceFirst("(?<=\\p{L})[.!?]+$","").trim();
    }
    public static List<String> candidates(VoiceSession session,boolean calculator,List<String> raw,String lastOwnPrompt) {
        if(session==null||raw==null)return Collections.emptyList();
        Map<String,String> meanings=new LinkedHashMap<>();
        for(String alternative:raw) {
            if(alternative==null||alternative.length()>4096)continue;
            String command=clean(removeOwnSuffix(alternative,lastOwnPrompt));
            if(command.isEmpty())continue;
            for(String variant:VoiceNumbers.interpretations(command)) {
                if(meanings.size()>=LIMIT)return new ArrayList<>(meanings.values());
                if(calculator) {
                    String expression=VoiceSession.canonicalCalculator(variant);
                    if(expression!=null&&!VoiceSession.calculate(expression).startsWith("Ошибка"))meanings.putIfAbsent(expression,expression);
                } else {
                    VoiceSession copy=session.semanticCopy();String before=copy.semanticKey();
                    String response=copy.handle(variant),after=copy.semanticKey();
                    String key=before.equals(after)?session.semanticNoop(variant,response):"state:"+after;
                    if(key!=null)meanings.putIfAbsent(key,variant);
                }
            }
        }
        return new ArrayList<>(meanings.values());
    }
}
