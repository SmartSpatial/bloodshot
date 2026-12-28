// Poses that replace rest vertices for one exposure: Patch3D's final mesh, or
// DynamicMesh3D's record stream (based on lolwierd/bloodshot@ea172a7, MIT).
// The stream and its rules mirror parse_patch in src/mac/pathtrace_dyn.h:
// [magic, records, flags, 0], then [mesh, vertices, poses, painted, payload].
#pragma once

// Point from[mesh] at the payload of each posed mesh.
static const char *pose_sources(Input in,const Patch *pose,const float **from) {
  const uint32_t *s=in.s;
  const float *d=pose->data;
  uint32_t meshes=in.ns/4,last=meshes-1;
  if (pose->mesh!=PatchMultiTag) {
    const uint32_t *t=s+4*last;
    if (!d || pose->mesh!=last || (t[1]&(MotionBit|PaintBit|GroomBit)) ||
        pose->n!=in.nv-8ull*t[0] || pose->n!=8ull*t[1])
      return "sampled pose must replace the entire final mesh";
    if (t[1]>PoseVertices || t[3]>PoseIndices) return PoseLimit;
    from[last]=d;
    return NULL;
  }
  uint32_t head[4];
  if (!d || pose->n<4) return "invalid Scene3D dynamic mesh packet";
  memcpy(head,d,sizeof head);
  if (head[0]!=PatchMultiMagic || !head[1] || head[1]>PatchMultiMax || head[3])
    return "invalid Scene3D dynamic mesh header";
  uint64_t at=4;
  for (uint32_t r=0;r<head[1];r++) {
    uint32_t rec[4];
    if (pose->n-at<4) return "truncated Scene3D dynamic mesh record";
    memcpy(rec,d+at,sizeof rec);
    at+=4;
    if (rec[0]>=meshes) return "invalid Scene3D dynamic mesh record";
    const uint32_t *t=s+4*rec[0];
    if (from[rec[0]]!=in.v+8ull*t[0]) return "duplicate Scene3D dynamic mesh writer";
    if ((t[1]&GroomBit) || !rec[1] || rec[1]!=(t[1]&CountMask) || rec[2]!=(t[1]&MotionBit ? 2u : 1u) ||
        rec[3]!=(t[1]&PaintBit ? 1u : 0u)) return "Scene3D dynamic mesh does not match bank layout";
    if (rec[1]>PoseVertices || t[3]>PoseIndices) return PoseLimit;
    uint64_t words=8*bank_vertices(t[1]);
    if (words>pose->n-at) return "Scene3D dynamic mesh payload out of range";
    from[rec[0]]=d+at;
    at+=words;
  }
  return at==pose->n ? NULL : "trailing data in Scene3D dynamic mesh packet";
}
static bool overlaps(const uint32_t *s,uint32_t meshes,uint32_t a) {
  for (uint32_t b=0;b<meshes;b++)
    if (b!=a && s[4*a]<s[4*b]+bank_vertices(s[4*b+1]) && s[4*b]<s[4*a]+bank_vertices(s[4*a+1])) return true;
  return false;
}
// Rebuild only the listed meshes. Commit once every one of them is valid, so
// an error leaves the bank at its last good exposure.
static const char *repose(Bank *b,Input in,const float **from,const uint32_t *dirty,uint32_t count) {
  Mesh *next=calloc(count,sizeof(Mesh));
  if (!next) return "Scene3D pose allocation failed";
  const char *err=NULL;
  for (uint32_t k=0;k<count && !err;k++) {
    uint32_t j=dirty[k],tag=in.s[4*j+1];
    next[k]=(Mesh){.span=b->meshes[j].span,.live=true,.version=b->version+1};
    if (!all_finite(from[j],8*bank_vertices(tag))) err="non-finite Scene3D vertex";
    else if ((tag&PaintBit) && !paint_valid(from[j]+8*pose_vertices(tag),tag&CountMask))
      err="Scene3D paint outside [0,1]";
    else if (!pt_mesh(next+k,from[j],in.i)) err="cannot rebuild Scene3D pose";
  }
  for (uint32_t k=0;k<count;k++) {
    if (err) { pt_free_tree(&next[k].tree); continue; }
    Mesh *m=b->meshes+dirty[k];
    if (!m->live) b->layout=next[k].version;
    pt_free_tree(&m->tree);
    *m=next[k];
    memcpy(b->vertices+8ull*m->span.start,from[dirty[k]],32*bank_vertices(m->span.count));
  }
  b->version+=!err;
  free(next);
  return err;
}
