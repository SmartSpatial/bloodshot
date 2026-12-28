// Transmissive boundaries. Ported from integrate_medium.h and mat_ext.h at
// equal dielectric priority. The host rejects priorities, dispersion, panes,
// optical shells and scattering volumes.
struct Path {
    Ray ray;
    uint mask,inside,limit,thin;
    vec3 weight,lastGloss;
    float spread,width,minAlpha,pdf,walked;
    bool receiver,caustic;
};

// Solids that contain the ray, innermost last. Only scenes with at least
// two solid dielectrics need more than Path.inside.
struct MediumStack { uint id[8]; uint n; };
uint mediumTop(MediumStack st) { return st.n==0u ? none : st.id[st.n-1u]; }
bool mediumHas(MediumStack st,uint id) {
    for (uint i=0u;i<st.n;i++) if (st.id[i]==id) return true;
    return false;
}
uint mediumAfterRemove(MediumStack st,uint id) {
    for (uint i=st.n;i>0u;i--)
        if (st.id[i-1u]==id) return i<st.n ? st.id[st.n-1u] : (st.n>1u ? st.id[st.n-2u] : none);
    return mediumTop(st);
}
uint mediumStep(inout MediumStack st,uint id,bool entering) {
    if (!entering) {
        for (uint i=st.n;i>0u;i--) {
            if (st.id[i-1u]!=id) continue;
            for (uint j=i;j<st.n;j++) st.id[j-1u]=st.id[j];
            st.n--;
            break;
        }
    } else if (!mediumHas(st,id)) {
        if (st.n<8u) st.id[st.n++]=id;
        else st.id[7]=id;
    }
    return mediumTop(st);
}
float mediumEta(MediumStack st,uint id,bool entering) {
    float ior=objects[id].medium.w;
    uint inner=mediumTop(st);
    if (entering) {
        if (inner==none) return 1./ior;
        float from=objects[inner].medium.w;
        return from==ior ? 1. : from/ior;
    }
    uint outer=mediumAfterRemove(st,id);
    if (outer==none) return ior;
    if (inner==outer && inner!=id) return 1.;
    float to=objects[outer].medium.w;
    return ior==to ? 1. : ior/to;
}

void filterGlossy(inout Path p,float alpha) {
    float fg=cam.tuning.w;
    if (fg>0.) p.minAlpha=max(p.minAlpha,saturate(alpha*(fg/(fg+1.))));
}
// An index-matched or absorbing straight crossing does not use up a bounce.
void freeCrossing(inout Path p) {
    if (p.thin<16u) { p.thin++; p.limit++; }
}

bool glint(Ray ray,uint mask,float width,float pitch,out vec3 color) {
    Hit h=traceRay(ray,mask,0.,far,0u,false);
    if (h.id==none) {
        if (cam.shutter.z==0.) return false;
        color=escaped(ray.d,0.,none,false);
        return true;
    }
    if (hasFog) return false;
    Object m=objects[h.id];
    if (hasMaps && m.finish.w==-3. && m.pbr.y!=0.) {
        color=studioBackface(m,-ray.d) ? vec3(0) :
            surfaceAt(h,ray,width+pitch*h.t,basis(ray.d),false).emission*lampSpecScale(m);
        return true;
    }
    if (m.finish.w<=0. && (m.medium.w>1. || m.pbr.y!=0. || peak(m.emit.xyz)<=0.)) return false;
    color=emitted(h.id,ray.o+h.t*ray.d,-ray.d)*lampSpecScale(m);
    return true;
}

// A finite absorbing slab. Transmission stays straight, so a clear slab
// keeps the density of the ray that reached it. The first reflection of a
// pixel may fork into a second path. Returns false when nothing is left.
bool slab(inout Path p,inout Path fork,inout vec3 light,Hit h,Surface s,uint bounce,uint depth,float u) {
    Object m=objects[h.id];
    vec3 n=s.axes[2],incoming=p.ray.d;
    float eta=1./m.medium.w,ci=saturate(abs(dot(incoming,n)));
    float ct=sqrt(saturate(1.-eta*eta*(1.-ci*ci)));
    vec3 R=(m.film.x>0. ? reflectance(h.id,ci) : vec3(dielectric(ci,eta,ct)))*saturate(m.surface.z);
    vec3 T=exp(-m.medium.xyz*(m.media.w/max(ct,.1)));
    vec3 q=1.-R,den=max(vec3(1.e-6),1.-R*R*T*T);
    vec3 reflected=R+q*q*R*(T*T)/den,passed=q*q*T/den,radiance;
    Ray mirror=Ray(offset(s.point,s.geometric),reflect(incoming,n));
    bool more=depth+1u<p.limit;
    if (p.inside==none && more && depth<4u && peak(reflected)>1.e-7 && glint(mirror,bounce,p.width,p.spread,radiance)) {
        light+=p.weight*reflected*radiance;
        reflected=vec3(0);
    }
    if (depth==0u && more && cam.shutter.z>0. && m.closeY.w==0. && peak(reflected)>1.e-4) {
        fork=p;
        fork.ray=mirror;
        fork.weight*=reflected;
        fork.mask=bounce;
        fork.lastGloss=vec3(1);
        reflected=vec3(0);
    }
    float rr=peak(reflected),tt=peak(passed),total=rr+tt;
    if (total<=1.e-12) return false;
    if (rr==0. || (tt>0. && u*total>=rr)) {
        p.weight*=passed/tt*total;
        p.ray=Ray(offset(s.point,-s.geometric),incoming);
        bool clear=(uint(m.offset.w)&512u)!=0u || automaticShadows();
        if (clear && p.pdf>0.) p.walked+=h.t;
        else {
            p.caustic=p.caustic || !clear;
            p.pdf=0.;
            p.walked=0.;
        }
        freeCrossing(p);
    } else {
        p.weight*=reflected/rr*total;
        p.ray=mirror;
        p.mask=bounce;
        p.lastGloss=vec3(1);
        p.receiver=false;
        p.pdf=0.;
        p.walked=0.;
    }
    return true;
}

// Isotropic GGX visible-normal microfacets (bsdf.c, pt_rough_dielectric).
bool frosted(inout Path p,Surface s,uint id,float eta,float rough,uint depth,vec3 u,
             out vec3 d,out bool transmit,out bool tir) {
    vec2 a=vec2(max(1.e-4,rough*rough));
    vec3 view=-p.ray.d*s.axes;
    d=vec3(0);
    transmit=false;
    tir=false;
    if (view.z<=1.e-6) return false;
    vec3 h=unit(s.axes*normalSample(view,a,disk(u.x,saturate(u.y))));
    float vh=min(1.,-dot(p.ray.d,h));
    if (vh<=1.e-6) return false;
    float ct=sqrt(saturate(1.-eta*eta*(1.-vh*vh)));
    vec3 rho=vec3(1);
    if (ct>0.) rho=objects[id].film.x>0. ? reflectance(id,s.front ? vh : ct) : vec3(dielectric(vh,eta,ct));
    float f=saturate((rho.x+rho.y+rho.z)/3.);
    float prob=depth<4u ? max(f,.15) : f;
    if (f<=1.e-6) prob=0.;
    else if (f>=1.-1.e-6 || ct<=0.) { prob=1.; tir=ct<=0.; }
    transmit=!(prob>=1. || (prob>0. && u.z<prob));
    d=unit(transmit ? eta*p.ray.d+(eta*vh-ct)*h : reflect(p.ray.d,h));
    vec3 l=d*s.axes;
    float side=transmit ? -1. : 1.;
    if (side*l.z<=0. || side*dot(d,s.geometric)<=0. || (transmit && dot(d,h)>=0.)) return false;
    l.z=abs(l.z);
    p.weight*=(transmit ? (1.-rho)/max(1.-prob,1.e-6) : rho/prob)*smith(l,a);
    return peak(p.weight)>0.;
}

// Refract through or reflect from a solid. A split smooth reflection
// contributes immediately only when it ends at a known emitter.
bool boundary(inout Path p,inout MediumStack stack,inout vec3 light,Hit h,Surface s,uint bounce,uint depth,
              Net net,uint key) {
    Object m=objects[h.id];
    vec3 n=s.axes[2],incoming=p.ray.d,d;
    float eta=hasNested ? mediumEta(stack,h.id,s.front) : (s.front ? 1./m.medium.w : m.medium.w);
    float u=draw(net,key+7u);
    bool transmit=false,tir,rough=hasRough && m.finish.w==0. && m.lamp.y>0.;
    if (rough) {
        if (!frosted(p,s,h.id,eta,m.lamp.y,depth,vec3(draw(net,key+8u),draw(net,key+9u),u),d,transmit,tir))
            return false;
    } else {
        float ci=saturate(-dot(n,incoming));
        float ct=sqrt(saturate(1.-eta*eta*(1.-ci*ci)));
        d=reflect(incoming,n);
        tir=ct<=0.;
        if (!tir) {
            vec3 rho=m.film.x>0. ? reflectance(h.id,s.front ? ci : ct) : vec3(dielectric(ci,eta,ct));
            float prob=(rho.x+rho.y+rho.z)/3.;
            vec3 radiance;
            if (p.inside==none && depth+1u<p.limit && depth<4u &&
                glint(Ray(offset(s.point,s.geometric),d),bounce,p.width,p.spread,radiance)) {
                light+=p.weight*rho*radiance;
                prob=0.;
            }
            transmit=u>=prob;
            if (transmit) d=unit(eta*incoming+(eta*ci-ct)*n);
            p.weight*=transmit ? (1.-rho)/(1.-prob) : rho/prob;
        }
    }
    if (transmit) {
        p.inside=hasNested ? mediumStep(stack,h.id,s.front) : (s.front ? h.id : none);
        p.spread*=eta;
        p.caustic=true;
        if (hasNested && abs(eta-1.)<1.e-4) freeCrossing(p);
    } else {
        p.mask=bounce;
        p.lastGloss=vec3(1);
        p.receiver=p.receiver && tir;
    }
    if (rough) {
        float alpha=max(1.e-4,sq(m.lamp.y));
        p.spread=max(p.spread,alpha);
        filterGlossy(p,alpha);
    }
    p.pdf=0.;
    p.ray=Ray(offset(s.point,transmit ? -s.geometric : s.geometric),d);
    return true;
}
