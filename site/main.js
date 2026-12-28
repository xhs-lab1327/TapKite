const $=(s,r=document)=>r.querySelector(s),$$=(s,r=document)=>[...r.querySelectorAll(s)],C=(x,a=0,b=1)=>Math.min(b,Math.max(a,x)),lp=(a,b,p)=>a+(b-a)*p,sg=(t,a,b)=>C((t-a)/(b-a));
const still=matchMedia('(prefers-reduced-motion:reduce)').matches,small=innerWidth<820;
const EN=document.documentElement.lang=='en',tr=(z,e)=>EN?e:z;
/* 壁纸：和宣传片同一段着色器，改成适配任意宽高 */
const hx=a=>a.flatMap(s=>[1,3,5].map(i=>parseInt(s.substr(i,2),16)/255));
const PAL={N:hx(['#02030a','#121a44','#5f74c4','#e3e9ff']),T:hx(['#03110f','#0c4a44','#4fc9a4','#c9ffe9']),V:hx(['#080418','#3a1da6','#b27bff','#f3d9ff']),B:hx(['#020b1c','#0b3f8f','#4fb2ff','#dff2ff']),R:hx(['#17040f','#8a1450','#ff7aa8','#ffe0ea']),E:hx(['#160503','#b1330d','#ff9f52','#ffe9c9'])};
const FS=`#version 300 es
precision highp float;uniform float t,rr;uniform vec2 rs,rc,ms;uniform float sy;uniform vec3 A[4],B[4];out vec4 o;
vec3 sc(vec2 p,vec3 P[4]){p+=vec2(.375,.5)+ms*.03;p.y-=sy;float a=-.42;p=mat2(cos(a),-sin(a),sin(a),cos(a))*p;
 vec3 c=mix(P[0],P[1],smoothstep(.2,1.5,p.y)*.8);
 for(int i=0;i<9;i++){float f=float(i),x=p.x;
  float y=1.21-f*.19+.12*sin(x*2.1+f*1.9+t*.32)+.055*sin(x*4.3-f*2.3-t*.41)+.02*sin(x*8.+f*4.+t*.3);
  float d=(y-p.y)*.86;if(d<0.){c=mix(c,c*(P[0]*.9+.02),.62*exp(d*16.));continue;}
  float w=.5+.5*sin(x*2.6+f*2.4+t*.22);
  vec3 k=mix(P[0],P[1],exp(-d*(4.+3.*w)));k=mix(k,P[2],exp(-d*(13.+16.*w))*(.18+.82*w));k+=P[3]*exp(-d*260.)*(.25+.75*w)*.7;
  k*=.88+.12*sin(d*60.+x*3.)*exp(-d*9.)+.06;c=mix(c,k,smoothstep(0.,.0022,d));}
 return c;}
float h(vec2 p){return fract(sin(dot(p,vec2(12.9898,78.233)))*43758.5453);}
void main(){float U=max(rs.y,rs.x*.72);vec2 p=(gl_FragCoord.xy-rs*.5)/U,q=p-rc;float r=length(q),e=r-rr;vec3 c;
 if(rr<=0.)c=sc(p,A);else{float g=exp(-e*e*700.);vec2 u=p-q/max(r,.001)*g*.07;c=e<0.?sc(u,B):sc(u,A);c+=g*g*vec3(.4)*smoothstep(1.4,.2,rr)+exp(-abs(e)*300.)*.6*smoothstep(1.5,.3,rr);}
 c+=(h(gl_FragCoord.xy)-.5)/160.;o=vec4(c,1);}`;
const cv=$('#wp'),gl=cv.getContext('webgl2',{antialias:false,powerPreference:'low-power'});
let U={},cur='E',nxt=null,rt=0,rc=[0,0],mx=0,my=0,sx=0,sm=0,dirty=true;
if(gl){const pr=gl.createProgram();for(const[y,s]of[[35633,`#version 300 es
void main(){vec2 p=vec2((gl_VertexID<<1)&2,gl_VertexID&2);gl_Position=vec4(p*2.-1.,0,1);}`],[35632,FS]]){const x=gl.createShader(y);gl.shaderSource(x,s);gl.compileShader(x);if(!gl.getShaderParameter(x,35713))console.error(gl.getShaderInfoLog(x));gl.attachShader(pr,x)}
 gl.linkProgram(pr);gl.useProgram(pr);for(const n of['t','rr','rs','rc','ms','sy','A','B'])U[n]=gl.getUniformLocation(pr,n)}
const size=()=>{const d=Math.min(devicePixelRatio||1,small?1.5:1.25);cv.width=cv.clientWidth*d;cv.height=cv.clientHeight*d;dirty=true};size();addEventListener('resize',size);
function pal(n,x,y){if(n==(nxt||cur))return;if(nxt)cur=nxt;if(still||!gl){cur=n;nxt=null;dirty=true;return}nxt=n;rt=performance.now();const w=cv.clientWidth,h=cv.clientHeight,u=Math.max(h,w*.72);rc=[(x-w/2)/u,(h/2-y)/u]}
addEventListener('pointermove',e=>{sx=e.clientX/innerWidth-.5;sm=e.clientY/innerHeight-.5},{passive:true});
let last=0;function wall(now){if(!gl||(now-last<(nxt?0:30)))return;if(still&&!dirty)return;last=now;dirty=false;mx=lp(mx,sx,.06);my=lp(my,sm,.06);
 let r=0;if(nxt){const p=(now-rt)/1100;if(p>=1){cur=nxt;nxt=null}else{const k=Math.pow(p,.72);r=.001+1.9*(k<.5?4*k*k*k:1-Math.pow(-2*k+2,3)/2)}}
 gl.viewport(0,0,cv.width,cv.height);gl.uniform1f(U.t,still?6:now/1000+6);gl.uniform1f(U.rr,r);gl.uniform2f(U.rs,cv.width,cv.height);gl.uniform2f(U.rc,...rc);gl.uniform2f(U.ms,-mx,my);gl.uniform1f(U.sy,.12*Math.sin(scrollY/innerHeight*.8));gl.uniform3fv(U.A,PAL[cur]);gl.uniform3fv(U.B,PAL[nxt||cur]);gl.drawArrays(4,0,3)}
/* 首屏：窗口风暴，一按全吸进去 */
const rnd=(s=>()=>(s=Math.imul(s^s>>>15,2246822519)+0x9e3779b9|0,((s^s>>>13)>>>0)/4294967296))(1327),T3='<i></i><i></i><i></i>';
const TP=[()=>`<div class=tb>${T3}${tr('群聊','Group chat')}<em>99+</em></div>`+tr(['在吗','急！！','收到请回复','今晚能上线吗','+1'],['You there?','URGENT!!','Please reply','Ship it tonight?','+1']).map((x,i)=>`<div class=bb style="margin-left:${i%2?90:20}px">${x}</div>`).join(''),
 ()=>`<div class=tb>${T3}${tr('报表_最终版_v7','report_final_v7')}</div><div class=gd>${Array.from({length:28},(_,i)=>`<b style="opacity:${.25+.6*rnd()}">${i<4?'':Math.floor(rnd()*900+100)}</b>`).join('')}</div>`,
 ()=>`<div class=tb>${T3}${tr('终端','Terminal')}</div><pre>$ npm run build\n<u>Error: failed</u>\n  at main.ts:42\n<u>Error: timeout</u>\n$ retry 3/3\n<u>Error: failed</u></pre>`,
 ()=>`<div class=tb>${T3}${tr('日历','Calendar')}</div>`+tr(['对齐需求','再对齐一次','又对齐需求','复盘对齐'],['Align on scope','Align again','Re-align','Align recap']).map((x,i)=>`<div class=bb style="border-left:8px solid ${['#ff8a3c','#3aa88c','#4b8bff','#a56bff'][i]}">${x}</div>`).join(''),
 ()=>`<div class=tb>${T3}${tr('方案','Proposal')}</div>${Array.from({length:8},()=>`<s style="width:${40+45*rnd()}%"></s>`).join('')}`,
 ()=>`<div class=al><b>!</b><div>${tr('存储空间不足<small>请清理后重试','Disk almost full<small>Free up space')}</small></div></div>`,
 ()=>`<div class=al><b style="background:#4b8bff">✉</b><div>${tr('你有 128 封新邮件<small>最早一封：3 天前','128 unread emails<small>Oldest: 3 days ago')}</small></div></div>`,
 ()=>`<div class=tb>${T3}${tr('图片','Photos')}</div><div style="margin:0 16px 4px;border-radius:14px;height:210px;background:linear-gradient(150deg,${['#ff9a5c,#7c2f35','#4fb2ff,#0b3f8f','#b27bff,#3a1da6','#4fc9a4,#0c4a44'][Math.floor(rnd()*4)]})"></div>`];
const top0=$('#top'),fx=$('#fx'),gh=$('#ghost'),N=small?44:84,ST=[];let mode=0,mt=0,PX=innerWidth/2,PY=innerHeight/2,auto,raf0=performance.now();
if(still)top0.classList.add('open');else{let h='';for(let i=0;i<N;i++){const k=i%TP.length,al=k==5||k==6;ST.push({a:i*2.39996+rnd()*.5,r:400+Math.pow(rnd(),.9)*860,z:i/N*4200,w:al?460:lp(360,540,rnd()),tx:lp(-24,24,rnd()),ty:lp(-30,30,rnd()),tz:lp(-16,16,rnd()),k:rnd()});h+=`<div class=sw style="width:${ST[i].w}px">${TP[k]()}</div>`}$('#tun').innerHTML=h;$$('.sw').forEach((e,i)=>{ST[i].e=e;ST[i].h=e.offsetHeight})}
function storm(now){if(mode>1||still||scrollY>innerHeight)return;const t=(now-raf0)/1000,s=Math.max(innerWidth/1440,innerHeight/1250,.62),tau=t*.22+1.1*(1-Math.exp(-t*1.6)),m=mode?(now-mt)/1000:0;
 const ox=(PX-innerWidth/2)/s,oy=(PY-innerHeight/2)/s;$('#tun').style.transform=`scale(${s})`;
 for(const w of ST){let z=(w.z+tau*1750)%4200-3500;const a=w.a+tau*.35+(z+3500)/4200*1.1;let x=Math.cos(a)*w.r*(innerWidth>innerHeight?1.35:.9),y=Math.sin(a)*w.r;const f=C((z+3500)/500)*C((700-z)/260),p=mode?sg(m,.12*w.k,.42+.2*w.k):0,q=p*p*p;
  if(p>0){const A=Math.atan2(y-oy,x-ox)+q*3.4,R=Math.hypot(x-ox,y-oy)*(1-q);x=Math.cos(A)*R+ox;y=Math.sin(A)*R+oy;z=lp(z,0,q)}
  w.e.style.transform=`translate(${-w.w/2}px,${-w.h/2}px) translate3d(${x}px,${y}px,${z}px) rotateX(${w.tx*(1+4*q)}deg) rotateY(${w.ty-x*.012}deg) rotateZ(${w.tz+q*260}deg) scale(${1-.96*q})`;w.e.style.opacity=p>=1?0:f*lp(.35,1,C((z+3500)/3000))}
 if(mode){const q=Math.pow(sg(m,.15,.6),3),H=$('#hold');H.style.transformOrigin=`${PX}px ${PY-H.offsetTop+H.offsetHeight/2}px`;H.style.transform=`translateY(-50%) rotate(${q*40}deg) scale(${1-.98*q})`;H.style.opacity=1-q*q;$('#veil').style.opacity=1-q;if(m>.66)burst()}}
function press(x,y){if(mode)return;clearTimeout(auto);mode=1;mt=performance.now();PX=x;PY=y;fx.style.transform=`translate(${x}px,${y}px)`;fx.innerHTML='<i class=dot></i>'+[0,.2,.4].map(d=>`<i class=in style="animation-delay:-${d}s"></i>`).join('')}
function burst(){mode=2;top0.classList.add('open');gh.style.opacity=0;fx.innerHTML='<i class=out></i><i class=out style="animation-delay:.1s"></i>';pal('T',PX,PY);top0.dataset.pal='T';setTimeout(()=>fx.innerHTML='',1200)}
/* 真按住 0.3 秒才算，轻点和滑动不算；没人按就自己演示一次 */
let ht;const heldOn=(el,fn)=>{let x,y;el.addEventListener('pointerdown',e=>{if(e.target.closest('a'))return;x=e.clientX;y=e.clientY;clearTimeout(ht);ht=setTimeout(()=>fn(x,y,el),300)});el.addEventListener('pointermove',e=>{if(Math.hypot(e.clientX-x,e.clientY-y)>12)clearTimeout(ht)});for(const n of['pointerup','pointercancel','pointerleave'])el.addEventListener(n,()=>clearTimeout(ht));el.addEventListener('contextmenu',e=>{if(!e.target.closest('a'))e.preventDefault()})};
const ord=['V','B','R','E','T'];heldOn(top0,(x,y)=>{if(!mode)press(x,y);else if(mode==2){fx.style.transform=`translate(${x}px,${y}px)`;fx.innerHTML='<i class=out></i>';const n=ord[(ord.indexOf(top0.dataset.pal)+1)%5];top0.dataset.pal=n;pal(n,x,y)}});
top0.addEventListener('pointerdown',()=>clearTimeout(auto));top0.addEventListener('pointerup',()=>{if(!mode)auto=setTimeout(demo,1800)});
function demo(){if(mode||scrollY>innerHeight*.6)return;const x=innerWidth*.5,y=innerHeight*.56;gh.style.opacity=1;gh.style.transform=`translate(${x}px,${y}px)`;setTimeout(()=>press(x,y),900)}
if(!still){gh.style.transform=`translate(${innerWidth*.86}px,${innerHeight*.95}px)`;auto=setTimeout(demo,3000)}
/* 场景：按时间点加 s1、s2…，动画全在样式里 */
$$('.ch').forEach(e=>{const a=e.textContent.split('|');let i=0;e.innerHTML=a.map(l=>(EN?l.split(' '):[l]).map(w=>{const s=[...w].map(c=>`<span style="--i:${i++}">${c}</span>`).join('');return EN?`<u>${s}</u>`:s}).join(' ')).join('<br>')});
$$('.ring').forEach(e=>e.innerHTML='<i></i><i></i><i></i>');
const MS=EN?[['M','#d9691f','Hike on Saturday?'],['L','#26856d','Forecast says rain'],['Y','#3470e0','Hot pot then'],['L','#26856d','Hot pot +1'],['G','#8a4fe6','+1'],['M','#d9691f','+1 +1 +1'],['Y','#3470e0','New place or the usual?'],['G','#8a4fe6','The usual!'],['L','#26856d','What time?'],['M','#d9691f','6 PM'],['G','#8a4fe6','How many of us?'],['Y','#3470e0','I count 8'],['M','#d9691f','@you book a big table?'],['L','#26856d','hahahahaha'],['G','#8a4fe6','@you hike photos, please'],['L','#26856d','Who has umbrellas??'],['Y','#3470e0','@you bring some?'],['L','#26856d','So, who has umbrellas?'],['G','#8a4fe6','Photos! Photos!']]:[['明','#d9691f','周六去爬山？'],['林','#26856d','天气说要下雨'],['鱼','#3470e0','那去吃火锅'],['林','#26856d','火锅 +1'],['果','#8a4fe6','+1'],['明','#d9691f','+1 +1 +1'],['鱼','#3470e0','上次那家还是老地方？'],['果','#8a4fe6','老地方！'],['林','#26856d','几点'],['明','#d9691f','六点'],['果','#8a4fe6','一共几个人'],['鱼','#3470e0','数了下，8 个'],['明','#d9691f','@你 订个大桌呗'],['林','#26856d','哈哈哈哈哈哈'],['果','#8a4fe6','@你 上次爬山的照片呢'],['林','#26856d','谁带伞？？'],['鱼','#3470e0','@你 带下伞呗'],['林','#26856d','所以谁带伞？'],['果','#8a4fe6','照片！照片！']];
$('#ml').innerHTML=MS.map(([a,c,m])=>`<div class=ms><i style="background:${c}">${a}</i><p>${m}</p></div>`).join('');
/* 播完停 6 秒，淡出重来；滑出视口就清零，再滑回来从头播 */
const TM=new Map(),steps=s=>s.dataset.t.split(',').map((_,i)=>'s'+(i+1)),stop=s=>{(TM.get(s)||[]).forEach(clearTimeout);TM.delete(s)};
function clear(s,all){s.classList.add('cut');s.classList.remove(...steps(s),'fade',...(all?['seen']:[]));if(s.id=='chat')$('#un').textContent=tr('12 条新消息','12 new');s.offsetWidth;s.classList.remove('cut')}
function play(s,soft){stop(s);const all=steps(s);if(still){s.classList.add('seen',...all);if(s.id=='chat')$('#un').textContent=tr('99+ 条新消息','99+ new');return}
 const L=[],at=(f,d)=>L.push(setTimeout(f,d));TM.set(s,L);
 const go=()=>{clear(s);s.classList.add('seen');const T=s.dataset.t.split(',').map(Number);T.forEach((d,i)=>at(()=>s.classList.add(all[i]),d));
  if(s.id=='chat')for(let i=0;i<=20;i++)at(()=>{const n=Math.round(lp(12,128,i/20));$('#un').textContent=(n>99?'99+':n)+tr(' 条新消息',' new')},400+i*50);
  if($('.st',s))at(()=>act==s&&!document.hidden?play(s,1):stop(s),T.at(-1)+6000)};
 if(soft){s.classList.add('fade');at(go,400)}else go()}
document.addEventListener('visibilitychange',()=>{if(!document.hidden&&act.dataset.t&&!TM.has(act))play(act,1)});
function rewind(){if(mode!=2)return;mode=0;raf0=performance.now();top0.classList.add('cut');top0.classList.remove('open');top0.dataset.pal='E';fx.innerHTML='';$('#hold').style.cssText='';$('#veil').style.opacity='';gh.style.opacity=0;gh.style.transform=`translate(${innerWidth*.86}px,${innerHeight*.95}px)`;top0.offsetWidth;top0.classList.remove('cut')}
$$('.st').forEach(e=>heldOn(e,(x,y)=>{const r=e.getBoundingClientRect(),d=document.createElement('div');d.className='tap';d.style.cssText=`left:${x-r.left}px;top:${y-r.top}px`;e.append(d);setTimeout(()=>d.remove(),700);play(e.parentNode)}));
let act=top0;const secs=$$('section');function where(){const m=innerHeight*.55;const s=secs.find(s=>{const r=s.getBoundingClientRect();return r.top<=m&&r.bottom>m});if(!s||s==act)return;act=s;const b=($('.st',s)||s).getBoundingClientRect();pal(s.dataset.pal,b.left+b.width/2,C(b.top+b.height/2,0,innerHeight));if(s.dataset.t){if(!TM.has(s))play(s)}else if(s==top0&&!still&&!mode){clearTimeout(auto);auto=setTimeout(demo,2600)}}
addEventListener('scroll',where,{passive:true});where();
if(!still){const io=new IntersectionObserver(L=>L.forEach(({target:s,isIntersecting:v})=>{if(v)return;if(s==top0)rewind();else if(s.dataset.t){stop(s);clear(s,1)}}));secs.forEach(s=>io.observe(s))}
let ly=scrollY;addEventListener('scroll',()=>{if(Math.abs(scrollY-ly)>6){$('header').classList.toggle('up',scrollY>ly&&scrollY>80);ly=scrollY}},{passive:true});
/* 胶囊里的声纹 */
const DC=$$('.cs canvas').map(c=>{c.width=300;c.height=144;return{c,x:c.getContext('2d'),ai:c.parentNode.classList.contains('ai')}});let dl=0;
function dots(now){if(now-dl<40&&dl)return;dl=now;for(const{c,x,ai}of DC){if(act!==c.closest('section')&&!still)continue;const t=now/1000;x.clearRect(0,0,300,144);for(let a=0;a<11;a++){const L=.3+1.9*Math.pow(Math.abs(Math.sin(t*4+a*.9)*Math.cos(t*2.3-a*.55)),.8);for(let b=0;b<5;b++){x.globalAlpha=C(L-Math.abs(b-2)+.6,.16,1);x.fillStyle=ai?`hsl(${lp(205,325,a/10)} 95% 68%)`:'#fff';x.beginPath();x.arc(16+a*26.5,20+b*26,8.5,0,7);x.fill()}}}}
if($('#cp'))$('#cp').onclick=async e=>{const b=e.target;try{await navigator.clipboard.writeText($('#cmd').textContent);b.textContent=tr('已复制','Copied')}catch{getSelection().selectAllChildren($('#cmd'));b.textContent=tr('已选中，按 ⌘C','Selected, press ⌘C')}setTimeout(()=>b.textContent=tr('复制','Copy'),2000)};
(function loop(now){wall(now);storm(now);if(!still||!dl)dots(now);requestAnimationFrame(loop)})(performance.now());
