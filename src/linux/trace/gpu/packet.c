// Depth-first nodes with escape links: a miss skips the entire subtree.
// A leaf references a count plus either IDs or triples of absolute vertex
// indices and the local triangle ID (the stable equal-t tie breaker).
#include "packet.h"
#include "../reservoir.h"
#include "../probes.h"

typedef struct {
  Node *nodes;
  uint32_t *words;
  size_t base,offset,nn,nw;
  V eye;
} Stream;
static void emit(Stream *s,const Tree *tree,unsigned i,const Bank *bank,const Span *span) {
  Node n=tree->nodes[i],*dst=s->nodes+s->nn++;
  *dst=n;
  if (n.count) {
    dst->start=s->offset+s->nw;
    s->words[s->nw++]=n.count;
    for (size_t k=n.start;k<n.start+n.count;k++) {
      unsigned id=tree->order[k];
      if (span) {
        const uint32_t *ix=bank->indices+span->index+3*id;
        for (int j=0;j<3;j++)
          s->words[s->nw++]=span->start+ix[j];
      }
      s->words[s->nw++]=id;
    }
  } else {
    dst->start=UINT32_MAX;
    // Bias the stackless order towards the primary rays. Camera-
    // independent BLASes stay resident. Change neither the candidate
    // sets nor the equal-distance tie keys in either hierarchy.
    unsigned r=0;
    if (!span) {
      Box a=node_box(tree->nodes[n.start]),b=node_box(tree->nodes[n.start+1]);
      V da=vmax(rgb(0),vmax(a.min-s->eye,s->eye-a.max));
      V db=vmax(rgb(0),vmax(b.min-s->eye,s->eye-b.max));
      r=dot(db,db)<dot(da,da);
    }
    emit(s,tree,n.start+r,bank,span);
    emit(s,tree,n.start+1-r,bank,span);
  }
  dst->count=s->base+s->nn;
}
static void append(Stream *s,const Tree *tree,const Bank *bank,const Span *span) {
  size_t first=s->nn;
  emit(s,tree,0,bank,span);
  for (size_t j=first;j<s->nn;j++)
    if (s->nodes[j].count==s->base+s->nn) s->nodes[j].count=UINT32_MAX;
}
static size_t aligned(size_t n) { return (n+3)&~(size_t)3; }
// Each binary SAH has (nodes + 1) / 2 leaves, each with one length word. A live
// mesh keeps room for any split of its triangles, on texels of its own, so a
// new pose never moves its neighbours.
static void size_mesh(Layout *p,const Mesh *m) {
  size_t n=m->span.length/3;
  if (m->live) p->words=aligned(p->words);
  p->nodes+=m->live ? 2*n-1 : m->tree.used;
  p->words+=m->live ? aligned(5*n) : (m->tree.used+1ull)/2+4*n;
}
static size_t tile_bytes(const Exposure *e,unsigned rows) {
  Batch t={.origin=lo(6,e->height-rows),.rows=rows};
  return pt_tile(e,&t);
}
// Layout and descriptor order must be a function of this exposure alone,
// not of which mips happened to be decoded by previous seeks or edits.
static const Mips *bound_role(const Maps *m,unsigned j) {
  static const Mips empty={0};
  const Image *image=m->images+j/2;
  return image->active&(1u<<(j%2)) ? &image->role[j%2] : &empty;
}
static bool mat_ext_active(const BsMatExt *ext,bool visible) {
  // pt_mediums_attach clears mask on optically inactive ior==1 null-medium boxes
  // so they can stay on wgpu; guard any still-visible medium_id defensively.
  return ext && (ext->present_bits || ext->matte_group || ext->weather_flags ||
                 (visible && ext->medium_id) ||
                 ext->triplanar_scale!=0.f || ext->dielectric_priority ||
                 ext->weave_warp || ext->weft_finish || ext->weft_anisotropy!=0.f ||
                 ext->specular_aa!=0.f || ext->sheer || ext->fiber_tt || ext->fiber_tint);
}
const char *pt_layout(const Exposure *e,Layout *p) {
  const World *w=e->world;
  const Bank *bank=w->bank;
  if (w->spheres) return "Scene3D SphereCloud3D is unsupported on wgpu";
  if (w->mediums) return "Scene3D Medium3D is unsupported on wgpu";
  if (w->alpha) return "Scene3D alpha_map is unsupported on wgpu";
  if (w->holdout) return "Scene3D holdout is unsupported on wgpu";
  if (w->dome && w->c[BS_CAM_HDRI_SOURCE]>0.f &&
      w->c[BS_CAM_HDRI_SOURCE]!=floorf(w->c[BS_CAM_HDRI_SOURCE]))
    return "Scene3D Environment3D.linear_filter is unsupported on wgpu";
  if (e->groups) return "Scene3D light-group AOVs are unsupported on wgpu";
  if (e->matte) {
    // Under auto/unset, fall back to CPU so matte is written instead of skipped;
    // explicit BLOODSHOT_TRACE=wgpu still renders other AOVs and skips matte.
    const char *mode=getenv("BLOODSHOT_TRACE");
    if (!mode || strcmp(mode,"wgpu")) return "Scene3D matte AOV is unsupported on wgpu";
  }
  for (unsigned j=0;j<w->count;j++)
    if (mat_ext_active(w->objects[j].ext,w->objects[j].mask!=0u))
      return "Scene3D MatExt is unsupported on wgpu";
  if (e->width>65535*8) return "Scene3D width exceeds wgpu dispatch limit";
  if (w->count*sizeof(DrawPacket)>BS_STORAGE_LIMIT) return "Scene3D draws exceed a 128 MiB wgpu binding";
  *p=(Layout){.vertices=bank->packed_nv/8};
  for (size_t j=0;j<bank->ns/4;j++)
    size_mesh(p,bank->meshes+j);
  p->words=aligned(p->words);
  for (unsigned j=0;j<w->count;j++) {
    const Mesh *m=w->objects[j].canopy;
    if (!m) continue;
    size_mesh(p,m);
    p->vertices+=2ull*(m->span.count&CountMask);
  }
  // Moving instances split differently on every exposure too.
  p->nodes+=2ull*w->count-1;
  p->words=aligned(p->words+2ull*w->count);
  const Maps *m=w->maps;
  p->sky=2*m->used;
  for (unsigned j=0;j<2*m->used;j++) {
    const Mips *img=bound_role(m,j);
    unsigned x=img->width,y=img->height;
    for (unsigned k=0;k<img->levels;k++) {
      p->sky+=(size_t)x*y;
      x=(x+1)/2; y=(y+1)/2;
    }
  }
  p->texels=p->sky+1+(w->dome ? (size_t)w->dome->width*w->dome->height : 0);
  // When any immutable table or geometry stream would exceed a storage
  // binding, address all four as unfiltered, byte-preserving texture pages.
  size_t limit=PageWidth*(size_t)MaxPages;
  if (p->nodes>limit/2 || p->words>limit*4 || p->vertices>limit/2 ||
      p->texels>limit) return "Scene3D table exceeds 8192^2 uint4 pages";
  size_t n=p->nodes*2,i=p->words/4,v=p->vertices*2,t=p->texels;
  if (n+i+v+t>2*limit) return "Scene3D tables exceed a 2 GiB wgpu budget";
  limit=BS_STORAGE_LIMIT/16;
  p->paged=n>limit || i>limit || v>limit || t>limit;
  // A wide strip can spend more space on halos than on the image. Find
  // an admissible number of rows before committing to a device exposure.
  p->rows=262144/e->width;
  if (!p->rows) p->rows=1;
  if (p->rows>e->height) p->rows=e->height;
  while (tile_bytes(e,p->rows)>BS_STORAGE_LIMIT) {
    p->rows/=2;
    if (!p->rows) return "Scene3D fields exceed a 128 MiB wgpu binding";
  }
  return NULL;
}
// Fill one range of the node and index tables, then write it at once.
static bool stage(Stream *s,const Layout *from,const Layout *to) {
  s->base=from->nodes;
  s->offset=from->words;
  s->nodes=calloc(to->nodes-from->nodes,sizeof(Node));
  s->words=calloc(aligned(to->words-from->words),4);
  if (s->nodes && s->words) return true;
  free(s->nodes);
  free(s->words);
  return false;
}
static void seek(Stream *s,const Layout *at) {
  s->nn=at->nodes-s->base;
  s->nw=at->words-s->offset;
}
static void flush(Compute *g,TraceBuffers *b,Stream *s) {
  pt_write(g,&b->nodes,s->base*sizeof(Node),s->nodes,s->nn*sizeof(Node));
  free(s->nodes);
  pt_write(g,&b->indices,s->offset*4,s->words,aligned(s->nw)*4);
  free(s->words);
}
static const char *hierarchy(Compute *g,TraceBuffers *b,const World *w,const Layout *p,
                             DrawPacket *draws,Batch *batch) {
  const Bank *bank=w->bank;
  size_t meshes=bank->ns/4;
  size_t nodes=p->nodes*sizeof(Node),words=p->words*4,vertices=p->vertices*32;
  // The bank is resident slot by slot: replace all of it when the layout
  // moved, otherwise only the meshes with a newer version. The device may have
  // missed host versions due to validation failures or CPU exposures.
  bool replace=b->bank_version<bank->layout || p->paged!=(b->nodes.view!=NULL) ||
               nodes>b->nodes.capacity || words>b->indices.capacity || vertices>b->vertices.capacity;
  Stream s={.eye=load3(w->c)};
  if (replace) {
    b->bank_version=0;
    uint32_t *roots=realloc(b->roots,meshes*4);
    if (!roots) return "cannot allocate mesh roots";
    b->roots=roots;
    if (!pt_reserve(g,&b->nodes,p->paged,nodes) || !pt_reserve(g,&b->indices,p->paged,words) ||
        !pt_reserve(g,&b->vertices,p->paged,vertices)) return "cannot reserve Scene3D geometry";
  }
  Layout at={0},end=at;
  for (size_t j=0,last;j<meshes;j=last) {
    const Mesh *m=bank->meshes+j;
    last=replace ? meshes : j+1;
    for (size_t k=j;k<last;k++)
      size_mesh(&end,bank->meshes+k);
    if (!replace && m->version<=b->bank_version) { at=end; continue; }
    at.words=aligned(at.words);
    if (!stage(&s,&at,&end)) return "cannot pack Scene3D hierarchy";
    for (size_t k=j;k<last;k++) {
      const Mesh *mesh=bank->meshes+k;
      if (mesh->live) at.words=aligned(at.words);
      seek(&s,&at);
      b->roots[k]=at.nodes;
      if (mesh->tree.used) append(&s,&mesh->tree,bank,&mesh->span);
      size_mesh(&at,mesh);
    }
    flush(g,b,&s);
    size_t cut=replace ? 0 : 8ull*m->span.start;
    pt_write(g,&b->vertices,cut*4,bank->vertices+cut,
             replace ? bank->packed_nv*4ull : 32*bank_vertices(m->span.count));
  }
  at.words=aligned(at.words);
  if (!stage(&s,&at,p)) return "cannot pack Scene3D hierarchy";
  seek(&s,&at);
  size_t next=bank->packed_nv/8;
  for (unsigned j=0;j<w->count;j++) {
    const Object *o=w->objects+j;
    const Mesh *mesh=o->canopy;
    if (!mesh) { draws[j].mesh=b->roots[o->mesh]; continue; }
    // Instances can share a rest mesh but not a pose: move both endpoints
    // together and use absolute indices just like any other swept BLAS.
    draws[j].mesh=s.base+s.nn;
    Span span=mesh->span;
    size_t count=2ull*(span.count&CountMask);
    span.start=next;
    append(&s,&mesh->tree,bank,&span);
    pt_write(g,&b->vertices,next*32,mesh->posed,count*32);
    next+=count;
  }
  batch->top=s.base+s.nn;
  append(&s,&w->tree,bank,NULL);
  flush(g,b,&s);
  b->bank_version=bank->version;
  return NULL;
}
static const char *atlas(Compute *g,TraceBuffers *b,const World *w,const Layout *plan) {
  const Dome *sky=w->dome;
  const Maps *m=w->maps;
  if (b->maps_version==m->version && b->sky==(sky ? sky->source : 0) &&
      plan->paged==(b->atlas.view!=NULL)) return NULL;
  b->maps_version=0;
  Table *table=&b->atlas;
  if (!pt_reserve(g,table,plan->paged,plan->texels*sizeof(V4))) return "cannot reserve Scene3D atlas";
  // A single longitude-latitude image can already be hundreds of MiB;
  // consume each mip directly, retaining only a bounded transfer window.
  size_t window=1u<<20;
  if (plan->texels<window) window=plan->texels;
  V4 *buf=calloc(window,sizeof(V4));
  if (!buf) return "cannot stage Scene3D textures";
  size_t first=2*m->used;
  for (unsigned j=0;j<2*m->used;j++) {
    const Mips *p=bound_role(m,j);
    unsigned x=p->width,y=p->height;
    // The first texel can be beyond 2^24. Descriptors are raw uint4;
    // converting this offset to float rounds into a neighbouring image.
    uint32_t header[4]={x,y,first,p->levels};
    memcpy(buf+j,header,sizeof header);
    for (unsigned k=0;k<p->levels;k++) {
      first+=(size_t)x*y;
      x=(x+1)/2; y=(y+1)/2;
    }
  }
  size_t start=0,filled=2*m->used;
  for (unsigned j=0;j<=2*m->used;j++) {
    const Mips *p=j<2*m->used ? bound_role(m,j) : NULL;
    unsigned x=p ? p->width : sky ? sky->width : 0;
    unsigned y=p ? p->height : sky ? sky->height : 0;
    unsigned levels=p ? p->levels : sky!=NULL;
    for (unsigned k=0;k<levels;k++) {
      const V *in=p ? p->pixels[k] : sky->pixels;
      size_t i=0;
      while (i<x*y) {
        size_t n=window-filled;
        if (n>x*y-i) n=x*y-i;
        if (p) {
          for (size_t q=0;q<n;q++)
            buf[filled+q]=(V4){in[i+q].x,in[i+q].y,in[i+q].z,0};
        } else {
          for (size_t q=0;q<n;q++)
            buf[filled+q]=(V4){in[i+q].x,in[i+q].y,in[i+q].z,sky->cdf[i+q]};
        }
        filled+=n; i+=n;
        if (filled==window) {
          pt_write(g,table,start*sizeof(V4),buf,filled*sizeof(V4));
          start+=filled; filled=0;
        }
      }
      x=(x+1)/2; y=(y+1)/2;
    }
  }
  buf[filled++]=(V4){0,0,0,1};
  pt_write(g,table,start*sizeof(V4),buf,filled*sizeof(V4));
  free(buf);
  b->maps_version=m->version;
  b->sky=sky ? sky->source : 0;
  return NULL;
}
const char *pt_pack(Compute *gpu,TraceBuffers *b,const World *w,const Layout *plan,Batch *batch) {
  b->nodes.written=b->indices.written=b->vertices.written=b->atlas.written=0;
  const char *err=atlas(gpu,b,w,plan);
  if (err) return err;
  memcpy(batch->camera,w->c,sizeof batch->camera);
  batch->map_pitch=w->map_pitch;
  batch->pilots=w->pilots;
  batch->mists=w->mists;
  batch->contact_range=w->contact_range;
  batch->contact_loss=w->contact_loss;
  batch->fog_sun_inscatter=w->fog_sun_inscatter;
  batch->fog_anisotropy=w->fog_anisotropy;
  batch->fog_pad=0.f;
  batch->fog0=w->fog0;
  batch->fog1=w->fog1;
  batch->lights=w->light_count;
  batch->sky=plan->sky; batch->env_p=w->env_p;
  batch->sw=w->dome ? w->dome->width : 1;
  batch->sh=w->dome ? w->dome->height : 1;
  size_t bytes=w->count*sizeof(DrawPacket);
  DrawPacket *packet=malloc(bytes);
  if (!packet) return "cannot stage Scene3D draw packets";
  err=hierarchy(gpu,b,w,plan,packet,batch);
  if (err) { free(packet); return err; }
  for (unsigned j=0;j<w->count;j++) {
    const Object *o=w->objects+j;
    DrawPacket *p=packet+j;
    p->m=o->m;
    p->nx.xyz=o->dual.x; p->nx.w=o->area;
    p->ny.xyz=o->dual.y; p->ny.w=o->pmf;
    p->nz.xyz=o->dual.z; p->nz.w=o->cdf;
    p->mask=o->mask;
    uint32_t count=o->canopy ? o->canopy->span.count : w->bank->meshes[o->mesh].span.count;
    p->span=count;
    p->light=j<w->light_count || j>=w->count-w->mists ? w->lights[j] : 0;
  }
  bool ok=bs_upload(gpu,&b->objects,packet,bytes);
  free(packet);
  return ok ? NULL : "cannot upload Scene3D draws";
}

// Read-only within the path kernel. Keep the whole (ping-ponged) probe
// lattice across strips, but only the usable rows of reservoir/backdrop.
// Explicit halo means an edge pixel has the same neighbours at any tiling.
size_t pt_tile(const Exposure *e,Batch *t) {
  const World *w=e->world;
  const float *c=w->c;
  unsigned width=e->width,height=e->height;
  t->cells=c[BS_CAM_PROBE_ITERS] ? c[BS_CAM_PROBE_W]*c[BS_CAM_PROBE_H]*c[BS_CAM_PROBE_D] : 0;
  size_t words=t->cells*2ull*sizeof(Probe)/sizeof(V4);
  t->coal=words;
  words+=pt_clusters(w,t);
  t->di_base=words;
  if (c[BS_CAM_DI_CANDIDATES] && (w->light_count || w->dome)) {
    unsigned last=t->origin+t->rows+6;
    if (last>height) last=height;
    t->di_origin=t->origin>6 ? t->origin-6 : 0;
    t->di_rows=last-t->di_origin;
    t->di_fields=pt_fields(e);
    words+=(size_t)t->di_rows*width*t->di_fields*sizeof(Reservoir)/sizeof(V4);
  }
  t->backdrop=UINT32_MAX;
  if (e->backdrop) {
    t->backdrop=words;
    words+=(size_t)t->rows*width;
  }
  return (words ? words : 1)*sizeof(V4);
}
