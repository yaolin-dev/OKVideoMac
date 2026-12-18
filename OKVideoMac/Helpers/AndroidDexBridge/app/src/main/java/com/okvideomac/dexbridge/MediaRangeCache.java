package com.okvideomac.dexbridge;

import java.io.*;
import java.util.*;

/** Small, memory-only sparse byte cache for an already verified representation.
 * Keys use proof identity, never URL text. Shared read lifetime is managed by
 * ProgressiveMediaRange. This retains bytes across HTTP reopen cycles. */
final class MediaRangeCache {
    static final int BLOCK = 256 * 1024, LIMIT = 16 * 1024 * 1024, MAX_ENTRIES = 1024;
    private static final LinkedHashMap<Key, byte[]> CACHE = new LinkedHashMap<>(64, .75f, true);
    private static int retained;
    private static final class Key {
        final Object owner; final long offset;
        Key(Object owner,long offset){this.owner=owner;this.offset=offset;}
        @Override public int hashCode(){return System.identityHashCode(owner)*31+Long.hashCode(offset);}
        @Override public boolean equals(Object other){return other instanceof Key && ((Key)other).owner==owner && ((Key)other).offset==offset;}
    }
    static synchronized int retainedBytes(){return retained;}
    static synchronized void clear(Object owner){
        Iterator<Map.Entry<Key,byte[]>> i=CACHE.entrySet().iterator();
        while(i.hasNext()){Map.Entry<Key,byte[]> e=i.next();if(e.getKey().owner==owner){retained-=e.getValue().length;i.remove();}}
    }
    static synchronized void put(Object owner,long offset,byte[] bytes){
        if(bytes.length==0 || bytes.length>BLOCK || offset<0)return;
        Key key=new Key(owner,offset);byte[] old=CACHE.get(key);
        if(old!=null && old.length>=bytes.length)return;
        if(old!=null){CACHE.remove(key);retained-=old.length;}
        while(retained+bytes.length>LIMIT || CACHE.size()>=MAX_ENTRIES){Key first=CACHE.keySet().iterator().next();retained-=CACHE.remove(first).length;}
        CACHE.put(key,bytes.clone());retained+=bytes.length;
    }
    static synchronized byte[] prefix(Object owner,long start,long end){
        Key found=null;
        for(Map.Entry<Key,byte[]> entry:CACHE.entrySet()){
            Key key=entry.getKey();
            if(key.owner==owner && key.offset<=start && start-key.offset<entry.getValue().length){found=key;break;}
        }
        if(found==null)return null;
        byte[] data=CACHE.get(found);int at=(int)(start-found.offset),count=(int)Math.min(data.length-at,end-start+1);
        return Arrays.copyOfRange(data,at,at+count);
    }
    static InputStream capture(Object owner,long start,InputStream input){
        return new FilterInputStream(input){
            long position=start;byte[] block=new byte[BLOCK];int used;boolean closed;
            final Object state=new Object();
            private void flush(){if(used!=0){put(owner,position-used,Arrays.copyOf(block,used));used=0;}}
            @Override public int read() throws IOException {byte[] b=new byte[1];return read(b,0,1)<0?-1:b[0]&255;}
            @Override public int read(byte[] b,int off,int len)throws IOException{
                synchronized(state){if(closed)throw new IOException("Media range closed");}
                // Do not hold the state lock while the source blocks: close()
                // must still cancel that read. A late return cannot touch the
                // released buffer or publish bytes after cancellation.
                int count=in.read(b,off,len);
                synchronized(state){
                    if(closed)throw new IOException("Media range closed");
                    if(count<0){flush();return count;}
                    for(int at=off,left=count;left>0;){int n=Math.min(left,BLOCK-used);System.arraycopy(b,at,block,used,n);used+=n;position+=n;at+=n;left-=n;if(used==BLOCK)flush();}
                    return count;
                }
            }
            @Override public long skip(long n)throws IOException{byte[] b=new byte[(int)Math.min(8192,Math.max(1,n))];long left=Math.max(0,n);while(left>0){int got=read(b,0,(int)Math.min(left,b.length));if(got<0)break;left-=got;}return Math.max(0,n)-left;}
            @Override public boolean markSupported(){return false;}
            @Override public void close()throws IOException{
                synchronized(state){if(closed)return;closed=true;flush();block=null;}
                super.close();
            }
        };
    }
    interface Opener {InputStream open()throws Exception;}
    static InputStream lazy(Opener opener){
        return new InputStream(){
            InputStream input;boolean closed;
            private InputStream stream()throws IOException{
                if(closed)throw new IOException("Media range closed");
                if(input==null)try{input=opener.open();}catch(IOException e){throw e;}catch(Exception e){if(e instanceof InterruptedException)Thread.currentThread().interrupt();throw new IOException("Media range reopen failed",e);}
                return input;
            }
            @Override public int read()throws IOException{return stream().read();}
            @Override public int read(byte[] b,int off,int len)throws IOException{return len==0?0:stream().read(b,off,len);}
            @Override public void close()throws IOException{closed=true;if(input!=null)input.close();}
        };
    }
}
