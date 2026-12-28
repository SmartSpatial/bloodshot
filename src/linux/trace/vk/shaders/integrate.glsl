// Height-exponential fog integrates over specular path length, respecting
// the near cutoff and the maximum opacity across all segments.
vec4 fog(Ray r,float t,float walked,float prior) {
    float start=max(0.,cam.fog0.w-walked);
    if (t<=start || prior>=cam.fog1.w) return vec4(0);
    float optical=cam.fog0.x*(t-start),falloff=cam.fog0.y;
    if (falloff>0.) {
        float a=-falloff*(r.o.y+start*r.d.y-cam.fog0.z);
        float b=-falloff*(r.o.y+t*r.d.y-cam.fog0.z);
        float u=max(a,b),d=abs(a-b);
        if (u< -80.) return vec4(0);
        float phi=d<1.e-4 ? 1.-.5*d+d*d/6. : (1.-exp(-min(d,80.)))/d;
        optical=u>80. ? far : optical*exp(u)*phi;
    }
    float opacity=min(1.-exp(-max(0.,optical)),(cam.fog1.w-prior)/max(1.e-6,1.-prior));
    vec3 color=cam.fog1.xyz;
    if (hasSun && cam.fogSunInscatter>0.) {
        for (uint j=0u;j<cam.lights;j++) {
            uint i=objects[j].light;
            if (objects[i].finish.w!=6.) continue;
            float g=cam.fogAnisotropy,mu=dot(r.d,unit(-objects[i].z.xyz));
            float den=max(.0001,1.+g*g-2.*g*mu);
            color+=objects[i].emit.xyz*(cam.fogSunInscatter*(1.-g*g)/(4.*pi*den*sqrt(den)));
        }
    }
    return vec4(color,opacity);
}

struct Result { vec3 light,diff; uint id; vec4 normalZ,tintRough; float second; };

// A lamp may scale its diffuse and specular contributions separately.
// Remember how much of it the diffuse lobe of the first surface received.
void lampSplit(inout Result r,inout vec3 after,vec3 value,vec3 diffPart,float ds,float ss) {
    if (peak(diffPart)<=0. || (ss>=1. && ds>=1.)) return;
    r.diff+=value*(diffPart*ds/max(vec3(1.e-10),diffPart*ds+(1.-diffPart)*ss));
    after+=value;
}

Result integrate(mat3 axes,vec2 pos,uint pixel,Net n) {
    Result result=Result(vec3(0),vec3(0),none,vec4(0,0,0,60000),vec4(1,1,1,-1),0.);
    float cone=2.*cam.eye.w/float(cam.size.y);
    Path p=Path(primary(axes,pos,n),1u,none,uint(cam.quality.y),0u,vec3(1),vec3(0),cone,0.,0.,0.,0.,false,false);
    Path fork=p;
    fork.weight=vec3(0);
    vec3 diffPart=vec3(0),after=vec3(0);
    for (uint branch=0u;branch<(hasGlass ? 2u : 1u);branch++) {
    MediumStack stack;
    stack.n=0u;
    float fogDist=0.,opacity=0.;
    bool fogPath=branch==0u;
    if (branch==1u) {
        if (peak(fork.weight)<=0.) break;
        p=fork;
        n.seed^=0x5bd1e995u;
    }
    for (uint depth=branch;depth<=p.limit;depth++) {
        uint key=depth*12u;
        bool terminal=depth==p.limit;
        Ray r=p.ray;
        Hit hit=traceRay(r,p.mask,0.,far,0u,false);
        if (hit.id==none) {
            uint back=depth==0u && cam.backdrop!=none ? pixel : none;
            result.light+=p.weight*escaped(r.d,p.pdf,back,terminal);
            break;
        }
        if (depth==0u) {
            result.id=hit.id;
            result.normalZ.w=hit.t*dot(r.d,axes[2]);
        } else if (branch==0u && depth==1u) result.second=hit.t;
        if (hasFog && !terminal && fogPath && p.inside==none) {
            vec4 haze=fog(r,hit.t,fogDist,opacity);
            result.light+=p.weight*haze.xyz*haze.w;
            p.weight*=1.-haze.w;
            opacity+=haze.w*(1.-opacity);
            fogDist+=hit.t;
        }
        if (hasGlass && p.inside!=none) {
            vec3 sigma=objects[p.inside].medium.xyz;
            vec3 att=exp(-sigma*hit.t);
            if (objects[p.inside].pbr.y==0.) {
                vec3 integral=mix(vec3(hit.t),(1.-att)/max(sigma,vec3(1.e-6)),greaterThan(sigma,vec3(1.e-6)));
                result.light+=p.weight*objects[p.inside].emit.xyz*integral;
            }
            p.weight*=att;
        }
        Object m=objects[hit.id];
        if (m.finish.w>0. || (!terminal && m.medium.w<=1. && m.pbr.y==0. && peak(m.emit.xyz)>0.)) {
            if (hasGlass && p.receiver && p.caustic && p.inside==none && automaticShadows()) break;
            float mis=1.;
            if (p.pdf>0. && m.finish.w>0.)
                mis=balance(p.pdf,lightPdf(hit.id,Ray(r.o-r.d*p.walked,r.d),hit.t+p.walked));
            float ds=lampDiffScale(m),ss=lampSpecScale(m);
            vec3 value=p.weight*emitted(hit.id,r.o+r.d*hit.t,-r.d)*mix(vec3(ds),vec3(ss),p.lastGloss)*mis;
            result.light+=value;
            if (hasSplit && depth==1u) lampSplit(result,after,value,diffPart,ds,ss);
            break;
        }
        if (terminal) break;
        p.width+=p.spread*hit.t;
        Surface s=surfaceAt(hit,r,p.width,depth==0u ? axes : basis(r.d),depth==0u);
        // Leaving a solid that a later one still overlaps changes nothing.
        if (hasNested && m.medium.w>1. && m.media.w==0. && !s.front && stack.n>0u && mediumTop(stack)!=hit.id) {
            p.inside=mediumStep(stack,hit.id,false);
            if (p.pdf>0.) p.walked+=hit.t;
            freeCrossing(p);
            p.ray=Ray(offset(s.point,-s.geometric),r.d);
            continue;
        }
        if (m.pbr.y!=0.) {
            bool card=m.finish.w==-3.;
            float ds=lampDiffScale(m),ss=card ? m.lamp.w : 1.;
            vec3 value=p.weight*s.emission*mix(vec3(ds),vec3(ss),p.lastGloss);
            if (card && studioBackface(m,-r.d)) value=vec3(0);
            result.light+=value;
            if (hasSplit && depth==1u) lampSplit(result,after,value,diffPart,ds,ss);
            if (card) break;
        }
        float residual=draw(n,key+11u);
        float clear=hasGlass && m.medium.w>1. ? m.lamp.w : 0.;
        bool transmit=hasGlass && m.medium.w>1. &&
            (residual<clear || (hasNested ? clear>=1. || (!s.front && p.inside!=none) || mediumHas(stack,hit.id)
                                          : p.inside!=none));
        if (depth==0u) {
            result.normalZ.xyz=s.axes[2];
            vec3 tint=s.base*mix(s.ao,1.,s.metal);
            result.tintRough=transmit ? vec4(1,1,1,-.5) : vec4(max(tint,vec3(.002)),s.rough);
        }
        uint bounce=4u|(4u<<uint(m.closeY.w));
        if (transmit) {
            if (m.finish.w==0. && m.media.w>0.) {
                if (!slab(p,fork,result.light,hit,s,bounce,depth,draw(n,key+7u))) break;
            } else if (!boundary(p,stack,result.light,hit,s,bounce,depth,n,key)) break;
            continue;
        }
        if (clear>0.) residual=(residual-clear)/(1.-clear);
        p.mask=bounce;
        if (p.minAlpha>0. && m.medium.w<=1.) {
            s.rough=max(s.rough,sqrt(p.minAlpha));
            s.coatRough=max(s.coatRough,sqrt(p.minAlpha));
        }
        Closure l=finish(hit.id,s,-r.d);
        if (depth==0u && cam.contactRange>0. && peak(l.kd)>0.) {
            Net probe=Net(n.seed+0x7ebf5b1du,n.index);
            float b=draw(probe,1u);
            vec3 d=basis(s.geometric)*vec3(disk(draw(probe,0u),b),sqrt(1.-b));
            if (traceRay(Ray(offset(s.point,s.geometric),d),2u,0.,cam.contactRange,0u,true).id!=none)
                l.kd*=1.-cam.contactLoss;
        }
        // If the last direct estimate competes with BSDF sampling,
        // trace that complementary ray all the way to a light or dome.
        bool sources=cam.lights!=0u || cam.envP>0.;
        bool last=depth+1u==p.limit && !(depth>0u && sources && l.ps+l.pc>0.);
        if (sources) {
            Split sun=direct(s,l,n,key,last);
            result.light+=p.weight*sun.total;
            if (hasSplit && depth==0u) result.diff+=p.weight*sun.diff;
        }
        if (last) break;
        float z=draw(n,key+10u);
        vec3 d=scatter(l,n,key,z,s.axes);
        vec3 normal=hasCoat && z<l.pc ? s.coatAxes[2] : s.axes[2];
        bool back=dot(d,normal)<0. || (l.through==0. && dot(d,s.geometric)<=0.);
        if (back && (l.through==0. || z<l.ps+l.pc)) break;
        Response f=evaluate(l,d,s.axes);
        p.pdf=f.pdf;
        p.walked=0.;
        if (!(p.pdf>1.e-9)) break;
        vec3 total=f.matte+f.spec;
        p.lastGloss=f.spec/max(vec3(1.e-10),total);
        if (hasSplit && depth==0u) {
            diffPart=f.matte/max(vec3(1.e-10),total);
            after=result.light;
        }
        p.weight*=total/p.pdf;
        if (peak(p.weight)<=0.) break;
        if (depth>=2u) {
            float survive=min(.96,sqrt(peak(p.weight)));
            if (residual>=survive) break;
            p.weight/=survive;
        }
        p.receiver=depth==0u;
        float br=z<l.pc ? l.gloss : (z<l.ps+l.pc ? sq(s.rough) : 1.);
        fogPath=fogPath && z<l.ps+l.pc && br<.25;
        p.spread=max(p.spread,.32*br);
        filterGlossy(p,br);
        p.ray=Ray(offset(s.point,back ? -s.geometric : s.geometric),d);
    }
    }
    if (hasSplit) {
        vec3 d=result.diff+(result.light-after)*diffPart;
        result.diff=clamp(d,vec3(0),max(result.light,vec3(0)));
    }
    return result;
}
