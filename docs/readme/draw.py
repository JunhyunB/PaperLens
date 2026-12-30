"""Draws the pictures of README.md and, with "-ko" in the name, README.ko.md (light and dark). Text becomes outlines, so they look the same on every computer.

    python3 docs/readme/draw.py [folder with the fonts]        # needs fonttools

Fonts, all from Google Fonts under the OFL and not kept here: STIX2.ttf and STIX2I.ttf (STIX Two Text, upright and
italic), NotoSerifKR.ttf, NotoSansKR.ttf, the variable files.
"""
import os, re, sys, functools
from fontTools.ttLib import TTFont
from fontTools.varLib import instancer
from fontTools.pens.svgPathPen import SVGPathPen
from fontTools.pens.transformPen import TransformPen
HERE=os.path.dirname(os.path.abspath(__file__)); OUT=HERE; FONTS=sys.argv[1] if len(sys.argv)>1 else os.path.join(HERE,'..','..','build','readme-drafts','fonts')
class Font:
    def __init__(s,file,**axes):
        path=file if file.startswith('/') else os.path.join(FONTS,file)
        s.f=TTFont(path,lazy=True)
        s.axes=axes
        s.gs=s.f.getGlyphSet(location=axes or None)
        s.cmap=s.f.getBestCmap(); s.upm=s.f['head'].unitsPerEm
        s.key=re.sub(r'\W','',os.path.basename(file).split('.')[0])+''.join(str(int(v)) for v in axes.values())
        s.asc=s.f['hhea'].ascent/s.upm; s.used={}
    def has(s,c): return ord(c) in s.cmap
    @functools.lru_cache(None)
    def adv(s,c): return s.gs[s.cmap[ord(c)]].width/s.upm
    @functools.lru_cache(None)
    def d(s,c):
        # 100-unit em, y down
        pen=SVGPathPen(s.gs,ntos=lambda v:('%.1f'%v).rstrip('0').rstrip('.').replace('-0.','-.') or '0')
        k=100/s.upm; s.gs[s.cmap[ord(c)]].draw(TransformPen(pen,(k,0,0,-k,0,0))); return pen.getCommands()
class Sheet:
    """collects glyph defs for one svg file"""
    def __init__(s): s.defs={}
    def gid(s,font,c):
        k='g%s_%x'%(font.key,ord(c))
        if k not in s.defs: s.defs[k]=font.d(c)
        return k
    def width(s,fonts,t,size,ls=0):
        return sum((s.pick(fonts,c).adv(c)*size+ls) for c in t)-(ls if t else 0)
    def pick(s,fonts,c):
        if not isinstance(fonts,(list,tuple)): return fonts
        for f in fonts:
            if f.has(c): return f
        raise KeyError(c)
    def text(s,fonts,t,x,y,size,fill=None,anchor='start',ls=0,attrs='',per=None):
        w=s.width(fonts,t,size,ls)
        if anchor=='middle': x-=w/2
        elif anchor=='end': x-=w
        out=[];k=size/100;cx=0
        for i,c in enumerate(t):
            f=s.pick(fonts,c)
            if c!=' ':
                extra=per(i,c) if per else ''
                out.append('<use href="#%s" x="%.1f"%s/>'%(s.gid(f,c),cx/k,extra))
            cx+=f.adv(c)*size+ls
        fa=' fill="%s"'%fill if fill else ''
        return '<g transform="translate(%.1f %.1f) scale(%.4g)"%s %s>%s</g>'%(x,y,k,fa,attrs,''.join(out))
    def path(s,fonts,t,x,y,size,anchor='start',ls=0):
        """one merged path, absolute coordinates (for clip paths and rasterising)"""
        w=s.width(fonts,t,size,ls)
        if anchor=='middle': x-=w/2
        elif anchor=='end': x-=w
        ds=[]
        for c in t:
            f=s.pick(fonts,c)
            if c!=' ':
                pen=SVGPathPen(f.gs,ntos=lambda v:'%.1f'%v); k=size/f.upm
                f.gs[f.cmap[ord(c)]].draw(TransformPen(pen,(k,0,0,-k,x,y))); ds.append(pen.getCommands())
            x+=f.adv(c)*size+ls
        return ''.join(ds)
    def wrap(s,fonts,t,size,width,ls=0):
        lines=[];cur=''
        for w in t.split(' '):
            n=(cur+' '+w).strip()
            if s.width(fonts,n,size,ls)<=width or not cur: cur=n
            else: lines.append(cur);cur=w
        if cur: lines.append(cur)
        return lines
    def svg(s,w,h,body,css='',defs='',title='',desc=''):
        g=''.join('<path id="%s" d="%s"/>'%kv for kv in s.defs.items())
        return ('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 %g %g" width="%g" height="%g" role="img">'%(w,h,w,h)
          +('<title>%s</title>'%title if title else '')+'<style>%s@media (prefers-reduced-motion:reduce){*{animation-play-state:paused!important}}</style><defs>%s%s</defs>%s</svg>'%(css,g,defs,body))
def save(name,text):
    os.makedirs(OUT,exist_ok=True); p=os.path.join(OUT,name); open(p,'w').write(text); print(name,round(len(text)/1024),'KB'); return p
ST=Font('STIX2.ttf',wght=400); SB=Font('STIX2.ttf',wght=700); SI=Font('STIX2I.ttf',wght=400); KS=Font('NotoSerifKR.ttf',wght=450); KSB=Font('NotoSerifKR.ttf',wght=700); KG=Font('NotoSansKR.ttf',wght=450); KGB=Font('NotoSansKR.ttf',wght=700)
# The words in the pictures that differ between the two pages.
WORDS=dict(en=dict(sub='Click the abstract and read it in seven languages.',tabs=('Translation','Compare'),tab=(336,98),line='Read up to here',btn='Download PaperLens.dmg',alt='The original slides out from behind the translation, and the sentence under the pointer lights up on both sides'),
  ko=dict(sub='Click any English paragraph. 영어 문단을 누르면 번역이 열립니다.',tabs=('번역','대조'),tab=(372,66),line='여기까지 읽음',btn='PaperLens.dmg 받기',alt='번역 화면 뒤에서 원문이 열려 나오고, 가리킨 문장의 원문이 함께 밝아진다'))
def out(kind,lang,d): return '%s%s-%s.svg'%(kind,'' if lang=='en' else '-'+lang,'dark' if d else 'light')
def pal(d): return dict(bg='#0d1117',fg='#e6edf3',mut='#8b949e',rule='#30363d',acc='#6ea2ff',hl='#6ea2ff',card='#151b23',arx='#7d8590') if d else dict(bg='#ffffff',fg='#1f2328',mut='#59636e',rule='#d1d9e0',acc='#2563eb',hl='#2563eb',card='#f6f8fa',arx='#7d8590')
def head(d,lang):
    word=WORDS[lang]
    p=pal(d); s=Sheet(); W,H=880,250
    b='<rect width="880" height="250" fill="%s"/>'%p['bg']
    b+='<g transform="translate(40 236) rotate(-90)">%s</g>'%s.text(ST,'PaperLens:latest  [macOS]',0,0,19,p['arx'])
    b+='<path d="M96 34H846" stroke="%s" stroke-width="3.4"/><path d="M96 148H846" stroke="%s" stroke-width="1.2"/>'%(p['fg'],p['fg'])
    b+=s.text(SB,'You Are Already Using It:',471,80,33,p['fg'],'middle')+s.text(SB,'A README That Translates Itself',471,122,33,p['fg'],'middle')
    b+=s.text([ST,KS],word['sub'],471,190,19.5,p['fg'],'middle')
    b+=s.text([SI,ST],'macOS 15 or later, Apple Silicon',471,222,17,p['mut'],'middle')
    # a pointer that clicks
    b+='<g><path d="M0 0v19l4.8-4.2 3.2 7 3.4-1.5-3.2-6.9 6.4-.6z" fill="%s" stroke="%s" stroke-width="1.4"/><animateTransform attributeName="transform" type="translate" dur="5s" repeatCount="indefinite" keyTimes="0;.3;.7;1" values="760 214;420 196;420 196;760 214" calcMode="spline" keySplines=".4 0 .2 1;0 0 1 1;.4 0 .2 1"/></g><circle cx="421" cy="197" r="4" fill="none" stroke="%s" stroke-width="2" opacity="0"><animate attributeName="r" dur="5s" repeatCount="indefinite" keyTimes="0;.36;.48;1" values="4;4;22;22"/><animate attributeName="opacity" dur="5s" repeatCount="indefinite" keyTimes="0;.359;.36;.48;1" values="0;0;.9;0;0"/></circle>'%(p['fg'],p['bg'],p['acc'])
    save(out('head',lang,d),s.svg(W,H,b,'','','A README that translates itself'))
KO=[["렌즈가 문장 위에 놓이면","그 문장의 원문이 함께 밝아진다."],["수식과 그림은 번역하지 않고","있던 자리에 그대로 둔다."],["읽던 자리에는 선을 그어 두고","다음에 거기서 다시 시작한다."]]
EN=[["When the lens rests on a sentence,","the original lights up with it."],["Equations and figures are left","untranslated, where they were."],["A line marks where you stopped, and","the next reading starts there."]]
def fig(d,lang):
    word=WORDS[lang]; tx,tw=word['tab']
    p=pal(d); s=Sheet(); W,H=880,446; T=13.0
    pc=lambda t:'%.2f%%'%(100*t/T)
    css='.a{animation-duration:%gs;animation-iteration-count:infinite;animation-timing-function:cubic-bezier(.3,0,.1,1)}'%T
    b='<rect width="880" height="446" fill="%s"/>'%p['bg']
    b+='<rect x="30" y="10" width="820" height="424" rx="12" fill="%s" stroke="%s"/>'%(p['card'],p['rule'])
    b+=''.join('<circle cx="%d" cy="34" r="6" fill="%s"/>'%(54+i*20,c) for i,c in enumerate(('#ff5f57','#febc2e','#28c840')))
    # segmented control
    b+='<rect x="%g" y="20" width="%g" height="28" rx="8" fill="%s" fill-opacity=".10"/><rect class="a sg" x="%g" y="22" width="%g" height="24" rx="6.5" fill="%s" stroke="%s"/>'%(tx,2*tw+4,p['fg'],tx+2,tw,p['bg'],p['rule'])+''.join(s.text(KG,t,tx+2+tw*(i+.5),39,14,p['fg'],'middle') for i,t in enumerate(word['tabs']))
    b+='<path d="M30 58H850" stroke="%s"/>'%p['rule']
    # panes: left slides from the centre, right comes out from behind it
    def para(rows,f,sz,cls,x,lang):
        o=''; y=128
        o+=s.text([SB,KSB],'2  방법' if lang=='ko' else '2  Method',x,y-22,19.5,p['fg'])
        for i,r in enumerate(rows):
            yy=y+22+i*74+(74 if i==2 else 0)
            for j,l in enumerate(r):
                w=s.width(f,l,sz)
                o+='<rect class="a h%d" x="%.1f" y="%.1f" width="%.1f" height="26" rx="4" fill="%s"/>'%(i,x-5,yy-19+j*29,w+10,p['hl'])+s.text(f,l,x,yy+j*29,sz,p['fg'])
        # the equation stays the same on both sides
        ey=y+22+2*74+18; cx=x+150
        o+=s.text([SI,ST],'L = − ',cx-92,ey+8,22,p['fg'])+s.text(ST,'Σ',cx-36,ey+11,30,p['fg'])+s.text(ST,' log ',cx-14,ey+8,22,p['fg'])+s.text(SI,'p',cx+30,ey+8,22,p['fg'])+s.text(ST,'(',cx+42,ey+8,22,p['fg'])+s.text(SI,'y',cx+50,ey+8,22,p['fg'])+s.text(ST,' | ',cx+60,ey+8,22,p['fg'])+s.text(SI,'x',cx+75,ey+8,22,p['fg'])+s.text(ST,')',cx+86,ey+8,22,p['fg'])
        return o
    left=para(KO,[ST,KS],18.5,'k',0,'ko'); right=para(EN,ST,19.5,'e',0,'en')
    b+='<g clip-path="url(#win)"><g class="a rp"><rect x="430" y="59" width="420" height="375" fill="%s"/><g transform="translate(478 0)">%s</g></g>'%(p['bg'],right)
    b+='<g class="a lp"><rect x="-190" y="59" width="830" height="375" fill="%s"/><rect class="a ed" x="640" y="59" width="26" height="375" fill="url(#sh)"/><path class="a ed" d="M640 59V434" stroke="%s"/></g>'%(p['bg'],p['rule'])
    b+='<g class="a lt"><g transform="translate(302 0)">%s</g></g></g>'%left
    o,c=1.4,11.6
    ez='animation-timing-function:cubic-bezier(.3,0,.1,1)'
    css+='@keyframes lt{0%%,%s{transform:translateX(0)}%s,%s{transform:translateX(-226px)}%s,100%%{transform:translateX(0)}}.lt{animation-name:lt}'%(pc(o),pc(o+.9),pc(c),pc(c+.8))
    css+='@keyframes lp{0%%,%s{transform:translateX(212px)}%s,%s{transform:translateX(-200px)}%s,100%%{transform:translateX(212px)}}.lp{animation-name:lp}'%(pc(o),pc(o+.9),pc(c),pc(c+.8))
    css+='@keyframes rp{0%%,%s{transform:translateX(-150px)}%s,%s{transform:translateX(0)}%s,100%%{transform:translateX(-150px)}}.rp{animation-name:rp}'%(pc(o),pc(o+.9),pc(c),pc(c+.8))
    css+='@keyframes ed{0%%,%s{opacity:0}%s,%s{opacity:1}%s,100%%{opacity:0}}.ed{animation-name:ed}'%(pc(o),pc(o+.2),pc(c+.5),pc(c+.8))
    css+='@keyframes sg{0%%,%s{transform:translateX(0)}%s,%s{transform:translateX(%gpx)}%s,100%%{transform:translateX(0)}}.sg{animation-name:sg}'%(pc(o),pc(o+.35),pc(c),tw,pc(c+.35))
    hs=[(3.2,5.6),(5.9,8.2),(8.6,10.9)]
    for i,(a,e) in enumerate(hs): css+='@keyframes h%d{0%%,%s{opacity:0}%s,%s{opacity:.2}%s,100%%{opacity:0}}.h%d{animation-name:h%d}'%(i,pc(a),pc(a+.18),pc(e),pc(e+.18),i,i)
    pts=[(0,560,300),(o-.35,tx+2+tw*1.55,42),(o+.7,tx+2+tw*1.55,42),(3.2,230,156),(5.4,300,160),(5.9,210,230),(8.0,290,233),(8.6,220,378),(10.7,300,380),(c-.3,tx+2+tw*.5,42),(c+.5,tx+2+tw*.5,42),(T,560,300)]
    css+='@keyframes cu{'+''.join('%s{transform:translate(%gpx,%gpx)}'%(pc(t),x,y) for t,x,y in pts)+'}.cu{animation-name:cu;animation-timing-function:cubic-bezier(.4,0,.2,1)}'
    b+='<path class="a cu" d="M0 0v19l4.8-4.2 3.2 7 3.4-1.5-3.2-6.9 6.4-.6z" fill="%s" stroke="%s" stroke-width="1.4"/>'%(p['fg'],p['bg'])
    b+='<rect x="30" y="10" width="820" height="424" rx="12" fill="none" stroke="%s"/>'%p['rule']
    defs='<clipPath id="win"><path d="M30.5 58.500H849.5V422a12 12 0 01-12 11.500H42.500a12 12 0 01-12-11.500z"/></clipPath><linearGradient id="sh"><stop offset="0" stop-color="#000" stop-opacity="%s"/><stop offset="1" stop-color="#000" stop-opacity="0"/></linearGradient>'%('.45' if d else '.12')
    save(out('fig',lang,d),s.svg(W,H,b,css,defs,word['alt']))
def line(d,lang):
    p=pal(d); p['acc']='#f0604f' if d else '#d9402f'; s=Sheet(); b='<rect width="880" height="40" fill="%s"/>'%p['bg']; t=WORDS[lang]['line']; w=s.width(KGB,t,14)
    b+='<path d="M0 20H%g" stroke="%s" stroke-width="2"/>'%(880-w-24,p['acc'])+s.text(KGB,t,880,25,14,p['acc'],'end')+'<circle r="4.5" cx="4" cy="20" fill="%s"/>'%p['acc']
    save(out('line',lang,d),s.svg(880,40,b))
def btn(d,lang):
    p=pal(d); s=Sheet(); b='<rect width="330" height="52" rx="4" fill="%s"/>'%p['fg']+s.text([SB,KSB],WORDS[lang]['btn'],165,34,20,p['bg'],'middle')
    save(out('btn',lang,d),s.svg(330,52,b))
for lang in WORDS:
    for d in (False,True): head(d,lang);fig(d,lang);line(d,lang);btn(d,lang)
