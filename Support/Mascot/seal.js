/* The live Seal mascot. One file, no libraries: WebGL2, fur drawn in shells.
   const s = new Seal(canvas, {coat:'lime'}); s.set('listen'); s.poke('nose'); */
class Seal {
  static COATS = {
    plush: {a:[.735,.845,.255], b:[.93,.945,.70], d:[.40,.53,.09], cheek:[1,.63,.42], eye:[.035,.045,.04], m:[.965,.925,.77]},
    lime:  {a:[.755,.88,.32], b:[.86,.93,.62], d:[.42,.60,.10], cheek:[1,.66,.44], eye:[.035,.05,.045], m:[.97,.945,.82]},
    snow:  {a:[.965,.955,.915], b:[1,1,.985], d:[.70,.68,.62], cheek:[1,.66,.58], eye:[.05,.08,.07], m:[1,.985,.94]},
    forest:{a:[.13,.42,.31], b:[.55,.80,.52], d:[.05,.20,.15], cheek:[.83,.95,.42], eye:[.02,.06,.045], m:[.80,.92,.68]},
    coral: {a:[1,.56,.44], b:[1,.82,.72], d:[.72,.25,.18], cheek:[1,.88,.45], eye:[.16,.05,.05], m:[1,.93,.84]},
  };
  /* Shapes. u: how high the face sits; ex, ey: the eyes; e: their size; m: muzzle; n: nose; w: whiskers; fl: flippers; fright: how far the fur jumps up when startled, less when it is long */
  static LOOKS = {
    now:      {len:.095, den:150, u:0, ex:.385, ey:.505, e:1, m:1, n:1, w:1, fl:1, side:0, shade:0, sh:.62,
      spots:[[0,1.06,.066],[-.175,.925,.066],[.175,.925,.066]], belly:[-.42,.66,.62], cheek:[.60,.36,.10], rest:[1.04,-.82,.80]},
    puff:     {tuft:1, len:.31, den:84, u:.02, ex:.30, ey:.50, e:1.22, m:.80, n:.9, w:.95, fl:.95, side:.8, shade:1, sh:.5,
      top:.84, base:.93, high:1.02, p:.92, dy:.10, floor:-.66,
      spots:[[0,.98,.07],[-.17,.88,.07],[.17,.88,.07]], belly:[-.40,.56,.56], cheek:[.52,.34,.10], rest:[1.0,-.78,.86], fright:.5},
  };
  static MODES = ['idle','listen','write','sealed','secret','sleep'];

  constructor(canvas, o = {}) {
    this.c = canvas; this.o = Object.assign({coat:'plush', look:'puff', lively:false, mode:'idle', interactive:true, zoom:1, cx:0, cy:.02, shells:34, shadow:true, dpr:2}, o);
    const gl = this.gl = canvas.getContext('webgl2', {antialias:true, alpha:true, premultipliedAlpha:true, preserveDrawingBuffer:!!o.keep});
    if (!gl) throw new Error('no webgl2');
    this.still = matchMedia('(prefers-reduced-motion: reduce)').matches;
    this.coat = Seal.COATS[this.o.coat]; this.L = Seal.LOOKS[this.o.look]; this.nextAct = 3; this.mess = 0; this.messT = 0; this.mode = this.o.mode; this.modeT = 0; this.t = 0;
    this.sp = {}; this.look = [0,0]; this.lookIdle = [0,0]; this.nextLook = 2; this.nextBlink = 1.6; this.blink = 0;
    this.act = null; this.poke4 = [0,0,9,0]; this.pet = 0; this.clicks = []; this.spin = 0; this.level = 0; this.flow = [0,0,0]; this.eyeHold = null;
    this._gl(); this._parts();
    if (this.o.interactive) this._input();
    this._loop = this._loop.bind(this);
    if (!o.manual) { new IntersectionObserver(e => { this.vis = e[0].isIntersecting; if (this.vis && !this.raf) { this.last = 0; this.raf = requestAnimationFrame(this._loop); } }).observe(canvas); }
  }
  set(mode) { if (mode !== this.mode) { this.mode = mode; this.modeT = 0; this.act = null; this._kick('sq', mode === 'sleep' ? -1.5 : 3.2); if (this.onmode) this.onmode(mode); } }
  setCoat(n) { this.o.coat = n; this.coat = Seal.COATS[n]; this._kick('sq', 3); }

  /* ---------- math ---------- */
  static mul(a,b){const r=new Float32Array(16);for(let i=0;i<4;i++)for(let j=0;j<4;j++)r[i*4+j]=a[j]*b[i*4]+a[4+j]*b[i*4+1]+a[8+j]*b[i*4+2]+a[12+j]*b[i*4+3];return r}
  static trs(p,x,y,z,s){ // columns are axes
    return new Float32Array([x[0]*s[0],x[1]*s[0],x[2]*s[0],0,y[0]*s[1],y[1]*s[1],y[2]*s[1],0,z[0]*s[2],z[1]*s[2],z[2]*s[2],0,p[0],p[1],p[2],1])}
  static at(x,y,z,s=[1,1,1],rx=0,ry=0,rz=0){
    const cx=Math.cos(rx),sx=Math.sin(rx),cy=Math.cos(ry),sy=Math.sin(ry),cz=Math.cos(rz),sz=Math.sin(rz);
    return Seal.trs([x,y,z],[cy*cz,cx*sz+sx*sy*cz,sx*sz-cx*sy*cz],[-cy*sz,cx*cz-sx*sy*sz,sx*cz+cx*sy*sz],[sy,-sx*cy,cx*cy],s)}

  /* ---------- springs ---------- */
  _s(k,target,f,z,dt){const s=this.sp[k]||(this.sp[k]={x:target,v:0});const w=f*6.283;const n=Math.max(1,Math.ceil(dt/.008)),h=dt/n;for(let i=0;i<n;i++){s.v+=(w*w*(target-s.x)-2*z*w*s.v)*h;s.x+=s.v*h}return s.x}
  _kick(k,v){if(!this.sp[k])this.sp[k]={x:0,v:0};this.sp[k].v+=v}

  /* ---------- GL ---------- */
  _gl() {
    const gl=this.gl;
    const common=`#version 300 es
precision highp float;
uniform mat4 uVP,uM; uniform vec4 uDef,uPoke; uniform vec3 uFlow; uniform float uT,uLevel,uPuff;
float kk(float y){return smoothstep(-.95,.75,y);}
vec3 deform(vec3 p){
  float s=uDef.x; float b=1.-smoothstep(-1.,1.1,p.y);
  float w=1./sqrt(s); p.xz*=mix(1.,w,.55+.9*b); p.y=(p.y+1.)*s-1.;
  float k=kk(p.y);
  float a=uDef.w*k; p.xz=mat2(cos(a),-sin(a),sin(a),cos(a))*p.xz;
  a=uDef.y*k; p.y+=1.; p.xy=mat2(cos(a),-sin(a),sin(a),cos(a))*p.xy;
  a=uDef.z*k; p.yz=mat2(cos(a),sin(a),-sin(a),cos(a))*p.yz; p.y-=1.;
  return p;}
vec3 dent(vec3 p){vec3 q=p-uPoke.xyz;float g=exp(-dot(q,q)*5.);return p-vec3(q.xy*-.25,1.)*uPoke.w*.42*g;}
`;
    const furV=common+`
layout(location=0) in vec3 aP; layout(location=1) in vec3 aN; layout(location=2) in vec3 aD; layout(location=3) in vec4 aC;
uniform float uLen,uN,uTuft,uMess; uniform vec3 uBase,uLight,uCheek;
out vec3 vN,vC,vW; out vec2 vU; out float vH;
vec2 oct(vec3 d){d/=abs(d.x)+abs(d.y)+abs(d.z);vec2 e=d.xy;if(d.z<0.)e=(1.-abs(e.yx))*vec2(e.x<0.?-1.:1.,e.y<0.?-1.:1.);return e;}
void main(){
  float h=float(gl_InstanceID)/(uN-1.); vH=h; vU=oct(aD);
  float L=uLen*aC.w;
  float n1=sin(aD.x*9.+aD.y*5.+1.)*sin(aD.y*11.-aD.z*6.), n2=sin(aD.y*8.+aD.x*13.)*cos(aD.z*7.+aD.x*4.);
  vec3 comb=vec3(n1*.35+aN.x*.15,-.42+n2*.25,.05);
  // long fur falls in tufts, and stands every which way once ruffled
  vec3 cl=vec3(sin(aD.x*17.+aD.y*9.+sin(aD.z*11.)*1.6),sin(aD.y*19.-aD.x*7.+sin(aD.x*13.)*1.4),sin(aD.z*15.+aD.y*12.));
  float m1=uMess*exp(-dot(aP-uPoke.xyz,aP-uPoke.xyz)*.35);
  m1*=smoothstep(.45,.85,length(aP-vec3(0.,.44,.85))); comb+=cl*(uTuft*.30+m1*.95); L*=1.+uTuft*.16*cl.x*cl.y;
  vec3 p=aP+aN*L*h*(1.+uPuff*smoothstep(.8,1.,aC.w));
  p+=(comb-aN*dot(comb,aN))*L*h*h*.75;
  p+=(uFlow-aN*dot(uFlow,aN))*L*h*h;
  float wave=sin(length(aP-vec3(0.,.35,.8))*11.-uT*9.);
  p+=aN*wave*uLevel*(.012+.05*h);
  vec4 q=uM*vec4(p,1.); q.xyz=dent(deform(q.xyz));
  vec3 b=deform((uM*vec4(aP,1.)).xyz), e=deform((uM*vec4(aP+aN*.02,1.)).xyz);
  vN=normalize(e-b); vW=q.xyz;
  vC=mix(uBase,uLight,aC.y); vC=mix(vC,uCheek,aC.x); vC*=1.-aC.z*.34;
  gl_Position=uVP*vec4(q.xyz,1.);
}`;
    const furF=`#version 300 es
precision highp float;
in vec3 vN,vC,vW; in vec2 vU; in float vH; uniform float uDen,uShade,uTuft,uGrain; uniform vec3 uDark,uEye; out vec4 o;
float hash(vec2 p){vec3 q=fract(vec3(p.xyx)*.1031);q+=dot(q,q.yzx+33.33);return fract((q.x+q.y)*q.z);}
void main(){
  vec2 g=vU*uDen, c=floor(g), f=fract(g)-.5; float r=hash(c), r2=hash(c+17.3);
  float d=length(f+(vec2(r,r2)-.5)*.45);
  float ht=.45+.55*r2, a=1.;
  if(vH>.001){ float w=.62*(1.-pow(vH/ht,1.6)); if(vH>ht) discard; float aa=fwidth(d)+.02; a=1.-smoothstep(w-aa,w+aa,d);
    a=mix(a,(1.-vH)*.55,clamp(fwidth(g.x)*1.1-.45,0.,1.)); if(a<.03) discard; }
  vec3 N=normalize(vN), V=normalize(uEye-vW), Lk=normalize(vec3(-.45,.85,.65));
  float df=dot(N,Lk)*.5+.5; df=df*df;
  float ao=mix(.52,1.,smoothstep(0.,.75,vH));
  float rim=pow(1.-max(dot(N,V),0.),2.6);
  vec3 col=mix(uDark,vC,clamp(ao*(.42+.8*df),0.,1.));
  a*=1.-uTuft*vH*.75*(1.-smoothstep(.0,.55,abs(dot(N,V)))); if(a<.02) discard;
  col*=mix(.93,.965,uGrain)+mix(.14,.07,uGrain)*r; col+=vC*rim*.30*(.35+.65*vH)*smoothstep(-.3,.8,N.y+.35);
  col+=vec3(1.,.98,.9)*pow(max(dot(N,normalize(Lk+V)),0.),7.)*.10*vH;
  col*=mix(1.,mix(.86,1.05,smoothstep(-1.05,.1,vW.y))*mix(.86,1.,smoothstep(0.,.75,dot(N,V))),uShade);
  o=vec4(col*a,a);
}`;
    const smV=common+`
layout(location=0) in vec3 aP; layout(location=1) in vec3 aN; layout(location=2) in vec3 aD;
out vec3 vN,vW,vP;
void main(){vec4 q=uM*vec4(aP,1.);vec3 b=deform(q.xyz);vP=aP;vW=dent(b);vN=mat3(uM)*(aN/ (vec3(dot(uM[0],uM[0]),dot(uM[1],uM[1]),dot(uM[2],uM[2]))));
 float a=uDef.w*kk(q.y);vN.xz=mat2(cos(a),-sin(a),sin(a),cos(a))*vN.xz;gl_Position=uVP*vec4(vW,1.);}`;
    const smF=`#version 300 es
precision highp float;
in vec3 vN,vW,vP; uniform vec3 uCol,uEye; uniform float uGloss,uKind,uProg; out vec4 o;
float seg(vec2 p,vec2 a,vec2 b){vec2 q=p-a,r=b-a;return length(q-r*clamp(dot(q,r)/dot(r,r),0.,1.));}
float over(float edge,float x,float px){return clamp((x-edge)/px+.5,0.,1.);} // step() over one pixel
void main(){
  vec3 N=normalize(vN),V=normalize(uEye-vW),L=normalize(vec3(-.45,.85,.65));
  if(!gl_FrontFacing)N=-N;
  float df=dot(N,L)*.5+.5; vec3 c=uCol;
  if(uKind>.5&&uKind<1.5&&vP.z>.9){ // the notepad
    float y=vP.y; float row=floor((.62-y)/.3); float ry=.62-(row+.5)*.3;
    float w=row<.5?.35:(mod(row,2.)<.5?.6:.45); float pr=clamp(uProg*4.-row,0.,1.);
    vec2 px=max(fwidth(vP.xy),1e-4); // printed with soft edges: beside a line of text the pad is 40 pixels wide
    float l=step(0.,row)*step(row,3.5)*step(.001,pr)*over(abs(y-ry),row<.5?.075:.05,px.y)*over(-.68,vP.x,px.x)*over(vP.x,-.68+pr*w*2.1,px.x);
    c=mix(c,row<.5?vec3(.08,.32,.23):vec3(.62,.70,.64),l);
    c=mix(c,vec3(.79,.31,.235),over(.80,y,px.y));
  }
  if(uKind>1.5&&uKind<2.5&&vP.z>0.){ // the wax, with the face pressed in
    float r=length(vP.xy); float e=min(length(vP.xy-vec2(-.27,.12))-.075,length(vP.xy-vec2(.27,.12))-.075);
    e=min(e,length((vP.xy-vec2(0.,-.06))*vec2(1.,1.5))-.11);
    vec2 w=vec2(abs(vP.x),vP.y); e=min(e,min(seg(w,vec2(.2,-.1),vec2(.46,-.14)),seg(w,vec2(.18,-.19),vec2(.38,-.29)))-.022);
    float ring=smoothstep(.035,.0,abs(r-.72)); c=mix(c,c*.72,step(r,.72)*.6); c=mix(c,c*.6,ring);
    c=mix(c,vec3(.97,.86,.78),smoothstep(.02,-.01,e));
  }
  vec3 H=normalize(L+V); float sp=pow(max(dot(N,H),0.),mix(18.,90.,uGloss));
  float fr=pow(1.-max(dot(N,V),0.),3.);
  c=c*(.55+.55*df)+vec3(1.)*sp*mix(.12,1.1,uGloss)+c*fr*.4+vec3(.35,.45,.38)*fr*.35*uGloss;
  o=vec4(min(c,1.),1.);
}`;
    const shV=`#version 300 es
layout(location=0) in vec2 aP; uniform mat4 uVP; uniform vec3 uS; out vec2 v; void main(){v=aP;gl_Position=uVP*vec4(aP.x*uS.x+uS.z,-1.04,aP.y*uS.y,1.);}`;
    const shF=`#version 300 es
precision highp float; in vec2 v; uniform float uA; out vec4 o; void main(){float r=length(v);float a=pow(max(1.-r,0.),1.7)*uA;o=vec4(vec3(0.,.03,.02)*a,a);}`;
    const prog=(v,f)=>{const p=gl.createProgram();for(const[t,s]of[[gl.VERTEX_SHADER,v],[gl.FRAGMENT_SHADER,f]]){const x=gl.createShader(t);gl.shaderSource(x,s);gl.compileShader(x);if(!gl.getShaderParameter(x,gl.COMPILE_STATUS))throw new Error(gl.getShaderInfoLog(x));gl.attachShader(p,x)}gl.linkProgram(p);if(!gl.getProgramParameter(p,gl.LINK_STATUS))throw new Error(gl.getProgramInfoLog(p));
      const u={};for(let i=0;i<gl.getProgramParameter(p,gl.ACTIVE_UNIFORMS);i++){const n=gl.getActiveUniform(p,i).name;u[n]=gl.getUniformLocation(p,n)}return{p,u}};
    this.fur=prog(furV,furF); this.sm=prog(smV,smF); this.sh=prog(shV,shF);
  }
  /* a sphere pushed into a shape; normals come from the finished surface */
  _mesh(nu,nv,shape,color){
    const gl=this.gl,P=[],D=[],C=[],I=[];
    for(let j=0;j<=nv;j++)for(let i=0;i<=nu;i++){const th=j/nv*Math.PI,ph=i/nu*2*Math.PI;const d=[Math.sin(th)*Math.sin(ph),Math.cos(th),Math.sin(th)*Math.cos(ph)];const p=shape(d);P.push(...p);D.push(...d);C.push(...(color?color(p,d):[0,0,0,1]))}
    const N=new Float32Array(P.length),e=1e-3;
    const nz=a=>{const l=Math.hypot(...a)||1;return a.map(x=>x/l)};
    for(let k=0;k<D.length;k+=3){const d=[D[k],D[k+1],D[k+2]];const t=Math.abs(d[1])<.9?[0,1,0]:[1,0,0];const x=nz([t[1]*d[2]-t[2]*d[1],t[2]*d[0]-t[0]*d[2],t[0]*d[1]-t[1]*d[0]]);const y=[d[1]*x[2]-d[2]*x[1],d[2]*x[0]-d[0]*x[2],d[0]*x[1]-d[1]*x[0]];
      const s=v=>shape(nz([d[0]+v[0]*e,d[1]+v[1]*e,d[2]+v[2]*e]));const m=x.map(q=>-q),w=y.map(q=>-q);const a=s(x),a2=s(m),b=s(y),b2=s(w);const u=[a[0]-a2[0],a[1]-a2[1],a[2]-a2[2]],v=[b[0]-b2[0],b[1]-b2[1],b[2]-b2[2]];
      N.set(nz([u[1]*v[2]-u[2]*v[1],u[2]*v[0]-u[0]*v[2],u[0]*v[1]-u[1]*v[0]]),k)}
    for(let j=0;j<nv;j++)for(let i=0;i<nu;i++){const a=j*(nu+1)+i,b=a+nu+1;I.push(a,b,a+1,b,b+1,a+1)}
    return this._vao(P,N,D,C,I)}
  _vao(P,N,D,C,I){const gl=this.gl,v=gl.createVertexArray();gl.bindVertexArray(v);[[P,3],[N,3],[D,3],[C,4]].forEach(([a,n],i)=>{if(!a)return;const b=gl.createBuffer();gl.bindBuffer(gl.ARRAY_BUFFER,b);gl.bufferData(gl.ARRAY_BUFFER,new Float32Array(a),gl.STATIC_DRAW);gl.enableVertexAttribArray(i);gl.vertexAttribPointer(i,n,gl.FLOAT,false,0,0)});
    const b=gl.createBuffer();gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER,b);gl.bufferData(gl.ELEMENT_ARRAY_BUFFER,new Uint32Array(I),gl.STATIC_DRAW);gl.bindVertexArray(null);return{v,n:I.length}}
  _tube(pts,r){ // r may taper
    const P=[],N=[],D=[],I=[],m=8;const sub=(a,b)=>a.map((x,i)=>x-b[i]),nz=a=>{const l=Math.hypot(...a)||1;return a.map(x=>x/l)},cr=(a,b)=>[a[1]*b[2]-a[2]*b[1],a[2]*b[0]-a[0]*b[2],a[0]*b[1]-a[1]*b[0]];
    pts.forEach((p,i)=>{const t=nz(sub(pts[Math.min(i+1,pts.length-1)],pts[Math.max(i-1,0)]));const x=nz(cr(t,[0,0,1])),y=cr(t,x);const R=r(i/(pts.length-1));for(let k=0;k<=m;k++){const a=k/m*6.2832,n=x.map((q,j)=>q*Math.cos(a)+y[j]*Math.sin(a));P.push(...p.map((q,j)=>q+n[j]*R));N.push(...n);D.push(0,0,0)}});
    for(let i=0;i<pts.length-1;i++)for(let k=0;k<m;k++){const a=i*(m+1)+k,b=a+m+1;I.push(a,b,a+1,b,b+1,a+1)}return this._vao(P,N,D,null,I)}

  _parts(){
    const ss=(a,b,x)=>{x=Math.min(1,Math.max(0,(x-a)/(b-a)));return x*x*(3-2*x)},mix=(a,b,t)=>a+(b-a)*t;
    // body: a drop with a soft neck, sitting on a flat base
    this.body=d=>{const t=(d[1]+1)/2;const w=mix(1.04,.91,ss(.25,.9,t));let y=d[1]*1.20+.14;if(y<-.70)y=-.70-(1-Math.exp(-(-.70-y)*2.6))*.26;return[d[0]*w,y,d[2]*w*.93]};
    const K=this.L;
    if(K.p)this.body=d=>{const t=(d[1]+1)/2,r=Math.hypot(d[0],d[2])||1e-6;const w=mix(K.base,K.top,ss(.12,1,t))*Math.pow(r,K.p)/r;let y=d[1]*K.high+K.dy;if(y<K.floor)y=K.floor-(1-Math.exp(-(K.floor-y)*2.6))*(.98+K.floor);return[d[0]*w,y,d[2]*w*.92]};
    // how far forward the surface is at a point of the face
    this.front=(x,y)=>{let d=[x,.3,.8];for(let i=0;i<24;i++){const p=this.body(d);d[0]+=x-p[0];d[1]+=(y-p[1])*.7;d[2]=Math.sqrt(Math.max(.02,1-d[0]*d[0]-d[1]*d[1]));const l=Math.hypot(...d);d=d.map(v=>v/l)}return this.body(d)[2]};
    const g=(p,x,y,r)=>p[2]>0?Math.exp(-((p[0]-x)**2+(p[1]-y)**2)/(r*r)):0;
    const spots=K.spots,bb=K.belly,ch=K.cheek,mx=.14*K.m,my=.35+K.u;
    const col=p=>{const ck=(g(p,-ch[0],ch[1],ch[2])+g(p,ch[0],ch[1],ch[2]))*.9;const bl=(1-ss(.86,1.08,Math.hypot(p[0]/bb[1],(p[1]-bb[0])/bb[2])))*(p[2]>0?1:0);let sp=0;for(const s of spots)sp+=1-ss(s[2]*.7,s[2]*1.15,Math.hypot(p[0]-s[0],p[1]-s[1]));
      const face=g(p,-K.ex,K.ey,.10*K.e**.6)+g(p,K.ex,K.ey,.10*K.e**.6)+g(p,-mx,my,.17*K.m)*.9+g(p,mx,my,.17*K.m)*.9;return[Math.min(1,ck),bl,p[2]>0?Math.min(1,sp):0,1-(K.len>.2?.9:K.len>.11?.76:.62)*Math.min(1,face)]};
    this.fzE=K.p?this.front(K.ex,K.ey)+(K.len>.2?.17:.045)+.03*(K.e-1):.862;this.fzM=K.p?this.front(.12,.36+K.u)+(K.len>.2?.15:.005):.875;
    if(this.o.icon)this.body=d=>[d[0]*1.75,d[1]*1.75+.36,d[2]*.76-.01];
    const q=this.o.detail||1;this.mBody=this._mesh(Math.round(180*q),Math.round(130*q),this.body,col);
    this.mPuff=this._mesh(56,40,d=>d,()=>[0,1,0,1]);
    // flipper: along -Y, shoulder to tip, flatter at the end
    this.mFlip=this._mesh(64,56,d=>{const t=(1-d[1])/2;return[d[0]*mix(.21,.25,ss(.2,.8,t)),-t*1.0+.08,d[2]*mix(.17,.095,t)]},(p,d)=>[0,0,0,1]);
    this.mTail=this._mesh(56,48,d=>{const t=(1-d[1])/2;const n=1-.16*Math.exp(-(d[0]*d[0])/.03)*ss(.85,1,t);return[d[0]*mix(.10,.27,ss(.1,.75,t)),-t*.74*n,d[2]*mix(.12,.07,t)]},()=>[0,.25,0,.9]);
    this.mBall=this._mesh(32,24,d=>d);
    this.mNose=this._mesh(40,28,d=>{const dip=.16*Math.exp(-(d[0]*d[0])/.05)*Math.max(0,d[1]);return[d[0]*(1-.62*Math.max(0,-d[1])),d[1]*(d[1]<0?1.15:.85)-dip*.5,d[2]]});
    const arc=[];for(let i=0;i<=18;i++){const a=(.12+.76*i/18)*Math.PI;arc.push([Math.cos(a),Math.sin(a)-.55,.0])}
    this.mArc=this._tube(arc,t=>.2*Math.sqrt(Math.max(.05,1-Math.pow(Math.abs(t*2-1),6))));
    // clear of the fur all the way, or hairs cut the tips into dots; the lower pair is shorter
    this.mWhisk=[1,.76].map(l=>{const w=[];for(let i=0;i<=12;i++){const t=i/12*l;w.push([t*.40,-.17*t*t+.02*t,(this.L.p?.03:-.07)*t*t])}return this._tube(w,t=>.0115*(1-t*.35))});
    this.mBox=this._mesh(48,32,d=>{const e=.16,s=v=>Math.sign(v)*Math.pow(Math.abs(v),e);const m=Math.max(...d.map(Math.abs));return d.map(v=>v/m)});
    this.mWax=this._mesh(96,40,d=>{const a=Math.atan2(d[1],d[0]),r=Math.hypot(d[0],d[1]);const w=1+.055*Math.sin(a*9)+.03*Math.sin(a*4+1);const R=Math.pow(r,.55)*w;const l=r||1;return[d[0]/l*R,d[1]/l*R,d[2]*.17]});
    this.mPen=this._tube([[0,0,0],[0,.10,0],[0,.12,0],[0,.9,0]],t=>t<.05?.004:.048);
    const gl=this.gl;this.quad=gl.createVertexArray();gl.bindVertexArray(this.quad);const b=gl.createBuffer();gl.bindBuffer(gl.ARRAY_BUFFER,b);gl.bufferData(gl.ARRAY_BUFFER,new Float32Array([-1,-1,1,-1,-1,1,1,1]),gl.STATIC_DRAW);gl.enableVertexAttribArray(0);gl.vertexAttribPointer(0,2,gl.FLOAT,false,0,0);gl.bindVertexArray(null);
  }

  /* ---------- pointer ---------- */
  _ray(e){const r=this.c.getBoundingClientRect();const x=(e.clientX-r.left)/r.width*2-1,y=1-(e.clientY-r.top)/r.height*2;return this._hit(x,y,r.width/r.height)}
  _hit(nx,ny,asp){const f=Math.tan(.245)/this.o.zoom;const o=[this.o.cx,this.o.cy+.12,6.2];const d=[nx*f*asp,ny*f-.0,-1];
    const c=[0,.12,0],q=[1.06,1.2,.98];const a=d.map((v,i)=>v/q[i]),b=o.map((v,i)=>(v-c[i])/q[i]);const A=a[0]**2+a[1]**2+a[2]**2,B=2*(a[0]*b[0]+a[1]*b[1]+a[2]*b[2]),C=b[0]**2+b[1]**2+b[2]**2-1,D=B*B-4*A*C;
    const pl=[o[0]+d[0]*6.2,o[1]+d[1]*6.2];if(D<0)return{hit:false,p:[pl[0],pl[1],0],pl};const t=(-B-Math.sqrt(D))/(2*A);return{hit:true,p:o.map((v,i)=>v+d[i]*t),pl}}
  _input(){
    const c=this.c;c.style.touchAction='pan-y';c.style.cursor='default';
    addEventListener('pointermove',e=>{const h=this._ray(e);this.ptr=h.pl;this.ptrT=this.t;if(this.down){const dx=e.clientX-this.lx,dy=e.clientY-this.ly;this.moved+=Math.hypot(dx,dy);if(h.hit&&this.moved>14){this.pet=1;this.poke4=[...h.p,.26];this.flow[0]+=dx*.05;this.flow[1]-=dy*.05;this._ruffle(dx,dy,2)}}else if(h.hit&&e.target===c&&this.lx!=null)this._ruffle(e.clientX-this.lx,e.clientY-this.ly,1,h.p);this.lx=e.clientX;this.ly=e.clientY;if(e.target===c)c.style.cursor=h.hit||this._flipHit(h.pl)?'pointer':'default'},{passive:true});
    c.addEventListener('pointerdown',e=>{const h=this._ray(e);this.lx=e.clientX;this.ly=e.clientY;this.moved=0;if(h.hit||this._flipHit(h.pl)){this.down=h;this.poke4=[...h.p,.0];this.press=true}});
    const up=()=>{if(this.down&&this.moved<=14)this.poke(this._zone(this.down),this.down.p);this.down=null;this.press=false};
    addEventListener('pointerup',up);addEventListener('pointercancel',()=>{this.down=null;this.press=false});
  }
  _ruffle(dx,dy,k,p){if(!this.L.tuft||this.still||this.mode==='sleep')return;const v=Math.min(60,Math.hypot(dx,dy));this.mess=Math.min(1.25,this.mess+v*.0011*k);this.messT=this.t;if(p&&this.poke4[3]<.16)this.poke4=[...p,Math.min(.14,.03+v*.004)];this.flow[0]+=Math.max(-.5,Math.min(.5,dx*.012));this.flow[1]-=Math.max(-.5,Math.min(.5,dy*.012))}
  _flipHit(p){return Math.abs(p[0])<1.3&&Math.abs(p[0])>.7&&p[1]<-.4&&p[1]>-1.05}
  _zone(h){const[x,y]=h.p;const yaw=(this.sp.tw?.x||0)*.6;if(Math.hypot(x-yaw,y-.42-this.L.u)<.25)return'nose';if(Math.abs(x)>.62&&y<-.35)return'flipper';if(y>.78+this.L.u)return'head';if(y>.2+this.L.u)return'cheek';return'belly'}
  /* a click on the seal */
  poke(zone='belly',p){
    const now=this.t;this.clicks=this.clicks.filter(t=>now-t<1.8);this.clicks.push(now);
    p=p||{nose:[0,.4,.9],head:[0,1.1,.3],belly:[0,-.3,.95],cheek:[.6,.4,.7],flipper:[.9,-.4,.3]}[zone];
    this.poke4=[...p,.55];this._kick('sq',-2.2);
    if(this.mode==='sleep'){this.set('idle');this.act={n:'startle',t:0,d:1.3};this._kick('sq',6);this._say('startle');return}
    if(this.clicks.length>=5){this.clicks=[];this.act={n:'spin',t:0,d:1.7};this._kick('sq',-3);this._say('spin');return}
    const m={nose:['sneeze',1.5],belly:['giggle',1.25],head:['nod',1.1],cheek:['shy',1.5],flipper:['wave',1.9]}[zone];
    this.act={n:m[0],t:0,d:m[1],side:p[0]<0?-1:1};this._say(m[0]);
  }
  _say(n){if(this.onreact)this.onreact(n)}

  /* ---------- frame ---------- */
  _loop(ts){if(!this.vis){this.raf=0;return}this.raf=requestAnimationFrame(this._loop);const dt=Math.min(.05,this.last?(ts-this.last)/1000:.016);this.last=ts;this.step(dt);this.draw();this.avg=(this.avg||16)*.95+dt*1000*.05;if(this.avg>27&&this.t-(this.cut||0)>1.5&&this.o.shells>14){this.cut=this.t;this.o.shells-=6;this.o.dpr=Math.max(1,this.o.dpr-.35)}}
  step(dt){
    const S=Math.sin,m=this.mode;this.t+=dt;this.modeT+=dt;const t=this.t,mt=this.modeT,q=this.still?0:1;
    let sq=1+S(t*(m==='sleep'?1.5:2.3))*(m==='sleep'?.022:.010)*q,lean=0,pitch=0,twist=0,eye=1,arc=0,puff=0,hop=0,yaw=0,near=0;
    let fl=[-1,1].map(k=>[k*this.L.rest[0],this.L.rest[1],this.L.rest[2]]),pad=0,wax=0,level=0,tail=S(t*1.7)*.10*q;
    // it looks at the pointer, or about by itself
    if(this.ptr&&t-this.ptrT<4){this.look=[Math.max(-1,Math.min(1,this.ptr[0]/2.4)),Math.max(-1,Math.min(1,(this.ptr[1]-.4)/2))]}
    else{this.nextLook-=dt;if(this.nextLook<0){this.nextLook=1.6+Math.random()*3;this.lookIdle=Math.random()<.4?[0,0]:[(Math.random()-.5)*1.3,(Math.random()-.5)*.6]}this.look=this.lookIdle}
    twist=this.look[0]*.55;pitch=-this.look[1]*.17;lean=-this.look[0]*.05;
    this.nextBlink-=dt;if(this.nextBlink<0){this.nextBlink=Math.random()<.2?.22:2+Math.random()*3.5;this.blink=1}this.blink=Math.max(0,this.blink-dt*7.5);eye=1-S(Math.min(1,this.blink)*Math.PI);
    if(m==='listen'){const sp=Math.max(0,S(t*.9)+.55);level=q*Math.min(1,sp)*(.45+.55*Math.abs(S(t*7.3)*S(t*3.1+1)));pitch+=.10;twist*=.45;lean+=.13+S(t*.8)*.05*q;twist-=.12;sq+=level*.018;puff=.12}
    if(m==='write'){pad=1;pitch=.15;twist=-.10+S(t*1.1)*.05;const w=mt%5/5,row=Math.floor(w*4),f=w*4-row;fl[0]=[-.40,-.44,1.27];fl[1]=[.02+f*.28+S(t*26)*.012,-.10-row*.12+S(t*31)*.012,1.34];this.prog=w}
    if(m==='sealed'){wax=1;fl=[[-.36,-.28,1.22],[.36,-.28,1.22]];if(mt>.35&&mt<2.6){arc=1}pitch-=.03;hop=q*Math.max(0,S(mt*7))*(mt<1.35?.10:0)}
    if(m==='secret'){fl=[[-.08,.34,1.22],[.08,.32,1.26]];twist=S(t*1.3)*.32*(mt>.8?1:0);pitch=.02;sq-=.02}
    if(m==='sleep'){eye=0;arc=-1;sq-=.30;pitch=.16;twist=.06;lean=S(t*.75)*.025*q;puff=.15;fl=[[-1.06,-.86,.72],[1.06,-.86,.72]];tail=.12}
    if(this.o.lively&&q&&(m==='idle')&&!this.act){this.nextAct-=dt;if(this.nextAct<0){this.nextAct=3+Math.random()*3.5;const all=['hop','lookin','wag','wave','wiggle','scratch'].filter(n=>n!==this.lastAct);const n=all[Math.floor(Math.random()*all.length)];this.lastAct=n;this.act={n,t:0,d:{hop:1.1,lookin:2.4,wag:1.6,wave:1.9,wiggle:1.4,scratch:1.8}[n],side:Math.random()<.5?-1:1}}}
    // ruffled enough and left alone, it shakes itself out
    if(this.mess>.55&&t-this.messT>.55&&!this.act&&m!=='sleep'){this.act={n:'shake',t:0,d:1.5};this._say('shake')}
    if(!this.act&&t-this.messT>3)this.mess=Math.max(0,this.mess-dt*.5);
    const a=this.act;if(a){a.t+=dt;const k=a.t/a.d,e=S(Math.min(1,k)*Math.PI);
      if(a.n==='giggle'){arc=1;lean+=S(a.t*24)*.07*(1-k);sq+=S(a.t*30)*.03*(1-k);if(!pad&&!wax)fl=[[-.36,-.36,1.0],[.36,-.36,1.0]]}
      if(a.n==='sneeze'){if(k<.5){sq+=.10*k*2;pitch-=.26*k*2;eye=1-k*1.7;puff=.5*k}else{if(!a.x){a.x=1;this._kick('sq',-9);this.flow[2]=3;this.flow[1]=-2}pitch+=.30*(1-k)*2;eye=0;arc=k<.8?-1:0}}
      if(a.n==='nod'){arc=1;pitch+=S(a.t*11)*.12*(1-k);sq-=.04*e}
      if(a.n==='shy'){twist=-a.side*.5*e;lean+=a.side*.13*e;eye=k<.8?0:1;arc=k<.8?1:0;puff=.35*e;if(!pad&&!wax)fl[a.side<0?0:1]=[a.side*.56,.22,1.05]}
      if(a.n==='wave'){const s=a.side>0?1:0;fl[s]=[a.side*(1.30+S(a.t*15)*.16),.72,.42];lean-=a.side*.09;arc=k<.7?1:0}
      if(a.n==='startle'){hop=Math.max(0,S(Math.min(1,k*2.4)*Math.PI))*.28;puff=1.1*(this.L.fright||1)*(1-k);eye=1;arc=0;fl=[[-1.35,.1,.3],[1.35,.1,.3]]}
      if(a.n==='spin'){const z=Math.min(1,k/.6),u=z*z*(3-2*z);yaw=u*Math.PI*4;hop=S(z*Math.PI)*.34;if(k>.6){lean+=S(a.t*8)*.16*(1-k)*2.4;eye=.45}else arc=1;fl=[[-1.35,-.15,.2],[1.35,-.15,.2]]}
      if(a.n==='hop'){const j=k<.5?k*2:k*2-1,h=S(j*Math.PI);hop=Math.max(0,h)*.20;sq+=(j<.12||j>.9)?-.10:.05*h;fl=fl.map((f,i)=>[(i?1:-1)*1.25,-.45+h*.35,.45]);tail+=.3*h}
      if(a.n==='lookin'){pitch+=.20*e;near=.34*e;twist*=1-e;lean+=a.side*.10*S(a.t*2.6)*e;if(k>.4&&k<.5)eye=0}
      if(a.n==='wag'){tail+=S(a.t*19)*.42*e;lean+=S(a.t*19)*.03*e;arc=k>.15&&k<.85?1:0}
      if(a.n==='wiggle'){lean+=S(a.t*13)*.13*e;twist+=S(a.t*13+1)*.18*e;sq+=Math.abs(S(a.t*13))*.03*e}
      if(a.n==='scratch'){const i=a.side>0?1:0;fl[i]=[a.side*(.62+S(a.t*30)*.05),.95+this.L.u+S(a.t*30)*.05,.42];lean+=a.side*.12*e;eye=.55;pitch+=.08*e}
      if(a.n==='shake'){const g=S(Math.min(1,k*1.25)*Math.PI),w=S(a.t*34);twist+=w*.75*g;lean+=S(a.t*34+.7)*.10*g;sq-=.05*g;puff=.8*g;eye=k<.86?0:1;arc=k<.86?-1:0;this.flow[0]=w*2.6*g;this.mess=Math.max(0,this.mess-dt*1.5);if(!pad&&!wax)fl=fl.map((f,i)=>[(i?1:-1)*(1.18+w*.1*g),-.55,.5]);if(k>=1){this.mess=0;this._kick('sq',3)}}
      if(k>=1)this.act=null}
    this.pet=Math.max(0,this.pet-dt*1.1);if(this.pet>.05&&m!=='sleep'){arc=1;pitch+=.08;sq-=.03;lean+=S(t*3)*.04}
    this.poke4[3]*=Math.exp(-dt*(this.press?0:9));if(this.press)this.poke4[3]+=(.42-this.poke4[3])*Math.min(1,dt*14);
    for(let i=0;i<3;i++)this.flow[i]=Math.max(-3,Math.min(3,this.flow[i]))*Math.exp(-dt*3.2);
    const px=this.sp.lean?.v||0,pt=this.sp.tw?.v||0,ps=this.sp.sq?.v||0;
    const st=this.st={sq:Math.max(.55,Math.min(1.35,this._s('sq',sq,2.6,.32,dt))),lean:this._s('lean',lean,2.1,.42,dt),pitch:this._s('pitch',pitch,1.9,.6,dt),tw:this._s('tw',twist,this.act&&this.act.n==='shake'?7:1.5,.75,dt),
      hop:hop,yaw,mess:this._s('mess',this.mess,4,.8,dt),near:this._s('near',near,1.8,.7,dt),arc,eye:Math.max(0,eye),puff:this._s('puff',puff,2.4,.5,dt),level:this._s('lev',level,3,.9,dt),pad:Math.max(0,this._s('pad',pad,2.6,.55,dt)),wax:Math.max(0,this._s('wax',wax,2.4,.42,dt)),tail:this._s('tail',tail,1.6,.4,dt)};
    st.flow=[this.flow[0]-pt*.45+px*.5+S(t*1.3)*.12*q,this.flow[1]-ps*.55,this.flow[2]];
    // long fur sways, but never over its face
    if(this.L.tuft)st.flow=st.flow.map(v=>.62*Math.tanh(v/.62));
    st.fl=fl.map((f,i)=>f.map((v,j)=>this._s('f'+i+j,v,2.7,.55,dt)));
  }
  draw(){
    const gl=this.gl,o=this.o,s=this.st,C=this.coat;const d=Math.min(o.dpr,devicePixelRatio||1)*(o.manual?1:1);
    if(!o.fixed){const w=Math.round(this.c.clientWidth*d),h=Math.round(this.c.clientHeight*d);if(this.c.width!==w||this.c.height!==h){this.c.width=w;this.c.height=h}}
    const W=this.c.width,H=this.c.height;if(!W||!H)return;gl.viewport(0,0,W,H);gl.clearColor(0,0,0,0);gl.clear(gl.COLOR_BUFFER_BIT|gl.DEPTH_BUFFER_BIT);
    const f=o.zoom/Math.tan(.245),n=1,F=20,eye=[o.cx,o.cy+.12,6.2];
    const P=new Float32Array([f*H/W,0,0,0,0,f,0,0,0,0,(F+n)/(n-F),-1,0,0,2*F*n/(n-F),0]);
    const cy=Math.cos(s.yaw),sy=Math.sin(s.yaw);
    eye[2]-=s.near*3;eye[1]+=s.near*.35;const VV=new Float32Array([1,0,0,0,0,1,0,0,0,0,1,0,-eye[0],-eye[1],-eye[2],1]);const VP0=Seal.mul(P,VV);
    const VP=Seal.mul(VP0,new Float32Array([cy,0,-sy,0,0,1,0,0,sy,0,cy,0,0,s.hop,0,1]));
    const def=[s.sq,s.lean,s.pitch,s.tw];
    gl.enable(gl.BLEND);gl.blendFunc(gl.ONE,gl.ONE_MINUS_SRC_ALPHA);gl.enable(gl.DEPTH_TEST);gl.depthFunc(gl.LEQUAL);
    const K0=this.L;if(o.shadow){gl.useProgram(this.sh.p);gl.disable(gl.CULL_FACE);gl.depthMask(false);gl.uniformMatrix4fv(this.sh.u.uVP,false,VP0);gl.uniform3f(this.sh.u.uS,(K0.p?1.6*K0.base/1.1:1.75)-s.hop*.8,K0.p?.8:.95,.04);gl.uniform1f(this.sh.u.uA,K0.sh-s.hop);gl.bindVertexArray(this.quad);gl.drawArrays(gl.TRIANGLE_STRIP,0,4);gl.depthMask(true)}
    const uni=(p)=>{gl.useProgram(p.p);const u=p.u;gl.uniformMatrix4fv(u.uVP,false,VP);gl.uniform4fv(u.uDef,def);gl.uniform4fv(u.uPoke,this.poke4);gl.uniform3fv(u.uEye,eye);if(u.uFlow)gl.uniform3fv(u.uFlow,s.flow);if(u.uShade)gl.uniform1f(u.uShade,this.L.shade);if(u.uTuft){gl.uniform1f(u.uTuft,this.L.tuft||0);gl.uniform1f(u.uMess,s.mess)};if(u.uT)gl.uniform1f(u.uT,this.t);if(u.uLevel)gl.uniform1f(u.uLevel,s.level);if(u.uPuff)gl.uniform1f(u.uPuff,s.puff)};
    const fur=(mesh,M,len,den,base,light,sh)=>{const u=this.fur.u,N=sh||o.shells;gl.uniformMatrix4fv(u.uM,false,M);gl.uniform1f(u.uLen,len);gl.uniform1f(u.uDen,den);gl.uniform1f(u.uN,N);gl.uniform3fv(u.uBase,base);gl.uniform3fv(u.uLight,light);gl.bindVertexArray(mesh.v);gl.drawElementsInstanced(gl.TRIANGLES,mesh.n,gl.UNSIGNED_INT,0,N)};
    const sm=(mesh,M,col,gloss=0,kind=0,prog=0)=>{const u=this.sm.u;gl.uniformMatrix4fv(u.uM,false,M);gl.uniform3fv(u.uCol,col);gl.uniform1f(u.uGloss,gloss);gl.uniform1f(u.uKind,kind);gl.uniform1f(u.uProg,prog);gl.bindVertexArray(mesh.v);gl.drawElements(gl.TRIANGLES,mesh.n,gl.UNSIGNED_INT,0)};
    const A=Seal.at;
    uni(this.fur);gl.uniform3fv(this.fur.u.uDark,C.d);gl.uniform3fv(this.fur.u.uCheek,C.cheek);gl.enable(gl.CULL_FACE);gl.cullFace(gl.BACK);
    const K=this.L,L=K.len;
    // flippers: shoulder to target. Twice: under the body's fur, then over it
    const flips=()=>{uni(this.fur);gl.enable(gl.CULL_FACE);s.fl.forEach((T,i)=>{const k=i?1:-1;const front=Math.min(1,Math.max(0,(T[2]-.45)/.6));const lo=Math.min(1,Math.max(0,(-.62-T[1])/.2)),p=[k*(.76-.02*front-.12*lo),-.08+Math.max(0,T[1])*.12-.44*lo,(.34+.24*front)*(1-lo)+.50*lo];let y=T.map((v,j)=>p[j]-v);const len=Math.hypot(...y);y=y.map(v=>v/len);
        let z=[k*.35*(1-front)+k*.25*front,.15,1];const dz=z[0]*y[0]+z[1]*y[1]+z[2]*y[2];z=z.map((v,j)=>v-y[j]*dz);const l=Math.hypot(...z);z=z.map(v=>v/l);const x=[y[1]*z[2]-y[2]*z[1],y[2]*z[0]-y[0]*z[2],y[0]*z[1]-y[1]*z[0]];
        fur(this.mFlip,Seal.trs(p,x,y,z,[(1-.14*lo)*K.fl,len/.92,(1+.15*lo)*K.fl]),(K.tuft?.19:Math.min(.13,L)*.85),K.tuft?58:64,C.a,C.b,26)})};
    // tail, behind and to the side; whatever is nearer goes last, or its soft edge is a pale line around it
    const tx=K.p?.84*K.base/1.13:.80;
    const drawTail=()=>{for(const k of[-1,1])fur(this.mTail,K.p?A(tx,-.72,-.30,[.86,.95,.95],0,-.35,2.45+s.tail+k*.40):A(tx,-.60,-.30,[.82,.86,.95],0,-.35,2.12+s.tail+k*.44),(K.tuft?.17:Math.min(.13,L)*.85),52,C.a,C.b,22)};
    const tailFirst=tx*sy+.30*cy>=0;if(!o.icon){if(tailFirst)drawTail();gl.depthMask(false);flips();gl.depthMask(true)}
    fur(this.mBody,A(0,0,0),o.icon?.085:L,o.icon?300:K.den,C.a,C.b);
    if(!tailFirst&&!o.icon)drawTail();
    // muzzle
    const fz=o.icon?.80:this.fzM,I=o.icon?1:0,fy=Math.min(1.32,1/s.sq);gl.uniform3fv(this.fur.u.uDark,C.m.map((v,i)=>v*(K.p?[.88,.84,.74]:[.70,.64,.50])[i]));if(K.p){gl.uniform1f(this.fur.u.uTuft,0);gl.uniform1f(this.fur.u.uGrain,1)}for(const k of[-1,1])fur(this.mPuff,A(k*.150*K.m,.345+K.u,fz,[.178*K.m,.150*fy*K.m,.135*K.m]),K.p?.05:.045,I?80:K.p?40:44,C.m,C.m,20);gl.uniform3fv(this.fur.u.uDark,C.d);if(K.p){gl.uniform1f(this.fur.u.uGrain,0);gl.uniform1f(this.fur.u.uTuft,K.tuft||0)}
    // the smooth face
    uni(this.sm);gl.disable(gl.CULL_FACE);if(K.tuft){gl.enable(gl.POLYGON_OFFSET_FILL);gl.polygonOffset(0,-90000*(1+2*s.puff))} // a stray hair doesn't cut the eyes or the whiskers, not even with the fur on end
    const open=s.arc===0?s.eye:0;
    for(const k of[-1,1]){const B=I?1.35:K.e,x=k*K.ex,y=K.ey,z=I?.745:this.fzE;
      if(s.arc!==0||open<.12){const up=s.arc>0?1:-1;sm(this.mArc,A(x,y,z+.035,[.078*B**.7,.060*B**.7*(s.arc===0?.45:up),.078],0,k*.35,0),C.eye,.5)}
      else{const e=.35+.65*open;sm(this.mBall,A(x,y,z,[.060*B,.066*e*B*fy,.05],0,k*.35,0),C.eye,1)
        if(open>.6)sm(this.mBall,A(x-.014*B+k*.008,y+.024*B,z+.046,[.014*B,.015*B,.010]),[1,1,1],0)}}
    sm(this.mNose,A(0,.470+K.u-(1-K.m)*.10,fz+.115*K.m,[.098*K.n,.068*fy*K.n,.062*K.n]),this.o.coat==='forest'?[.03,.10,.075]:[.17,.145,.135],.12);
    for(const k of[-1,1])for(const j of[0,1])sm(this.mWhisk[j],A(k*.29*K.m,.375+K.u-j*.06,fz+.11*K.m,[k*(.82-j*.10)*K.w,1.35,1.15],0,0,k*(-.10-j*.34)),this.o.coat==='forest'?[.80,.92,.68]:[.36,.27,.20],.1);
    if(K.tuft)gl.polygonOffset(0,-24000);
    if(s.pad>.02){const g=s.pad;sm(this.mBox,A(-.02,-.30,1.24,[.34*g,.36*g,.022*g],-.22,.10,.06),[.98,.99,.95],.05,1,this.prog||0)}
    if(s.wax>.02){const g=s.wax;sm(this.mWax,A(0,-.26,1.25,[.37*g,.37*g,.37*g],-.08,0,Math.sin(this.t*1.6)*.07+(1-g)*2),[.70,.16,.14],.45,2)}
    if(s.pad>.02){const T=s.fl[1],g=s.pad;sm(this.mPen,A(T[0]-.06,T[1]+.0,T[2]+.02,[g,.62*g,g],.55,0,-.55),[.98,.78,.22],.4)}
    gl.disable(gl.POLYGON_OFFSET_FILL);
    if(!o.icon)flips();
  }
}
if (typeof window !== 'undefined') window.Seal = Seal;
