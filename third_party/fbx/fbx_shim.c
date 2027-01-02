/* An .fbx file as one flat buffer, for editor/importer_fbx.mojo to build a glTF document from. ufbx (the folder ufbx/)
   reads the file; this file picks out what an importer uses: nodes, triangle meshes split by material, skins, sampled clips,
   material names and embedded pictures.

   ufbx is asked for glTF's conventions: metres, Y up, right-handed, transforms that are plain translation / rotation /
   scale (FBX pivots, geometry transforms and scale inheritance are worked into geometry or extra nodes).

   Buffer, little-endian, no padding; `str` is u32 length + bytes:
     u32 nodes;     each: str name, i32 parent (-1), i32 mesh (-1), i32 skin (-1), f64 translation[3] rotation[4] scale[3]
     u32 meshes;    each: str name, u32 primitives; each: i32 material (-1), u32 vertices, u32 indices, u32 flags,
                    f32 positions, f32 normals, [flag 1] f32 uv, [flag 2] u16 joints[4] then f32 weights[4], u32 indices
     u32 skins;     each: str name, u32 joints, u32 node per joint, f32 inverse bind matrix[16] per joint
     u32 clips;     each: str name, u32 channels; each: u32 node, u32 path (0 translation, 1 rotation, 2 scale), u32 keys,
                    f32 times, f32 values
     u32 materials; each: str name
     u32 pictures;  each: str name, u32 length, bytes */
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include "ufbx.h"

#define MEMORY_LIMIT ((size_t)2 << 30)
#define MAX_JOINTS 65535
#define HAS_UV 1u
#define HAS_SKIN 2u

typedef struct {
    uint8_t *data;
    size_t len, cap;
    const char *error; /* the first thing that went wrong, or NULL */
} Out;

static void put(Out *o, const void *p, size_t n) {
    if (o->error || n == 0) return;
    if (n > MEMORY_LIMIT || o->len + n > MEMORY_LIMIT) {
        o->error = "the scene is larger than 2 GiB";
        return;
    }
    if (o->len + n > o->cap) {
        size_t cap = o->cap ? o->cap : 65536;
        while (cap < o->len + n) cap *= 2;
        uint8_t *d = (uint8_t *)realloc(o->data, cap);
        if (!d) {
            o->error = "out of memory";
            return;
        }
        o->data = d;
        o->cap = cap;
    }
    memcpy(o->data + o->len, p, n);
    o->len += n;
}

static void put_u32(Out *o, size_t v) {
    uint32_t x = (uint32_t)v;
    put(o, &x, 4);
}

static void put_i32(Out *o, int32_t v) { put(o, &v, 4); }

/* -0 becomes 0, so that two corners that differ only in that stay one vertex */
static float number(Out *o, double v) {
    float f = (float)v + 0.0f;
    if (!(f - f == 0)) {
        if (!o->error) o->error = "a number in the file is infinite or not a number";
        return 0;
    }
    return f;
}

static void put_f32(Out *o, double v) {
    float f = number(o, v);
    put(o, &f, 4);
}

static void put_f64(Out *o, double v) {
    number(o, v);
    v += 0.0;
    put(o, &v, 8);
}

static void put_str(Out *o, ufbx_string s) {
    put_u32(o, s.length);
    put(o, s.data, s.length);
}

static void *take(Out *o, size_t count, size_t size) {
    if (o->error) return NULL;
    if (count > MEMORY_LIMIT / size) {
        o->error = "the scene is larger than 2 GiB";
        return NULL;
    }
    void *p = calloc(count ? count : 1, size);
    if (!p) o->error = "out of memory";
    return p;
}

/* ------------------------------------------------------------------ skins */

/* The joints of a skin: every bone with weights and the nodes between them up to their lowest common ancestor, parents
   first (ufbx orders nodes by depth). Exporters leave out bones without weights, and a skeleton needs them to hang
   together. `mark[node]` is the joint number + 1. */
static uint32_t collect_joints(Out *o, const ufbx_scene *scene, const ufbx_skin_deformer *skin, uint32_t *mark) {
    size_t n = scene->nodes.count;
    memset(mark, 0, n * sizeof(uint32_t));
    const ufbx_node *top = NULL;
    for (size_t i = 0; i < skin->clusters.count; i++) {
        const ufbx_node *b = skin->clusters.data[i]->bone_node;
        if (!b) continue;
        mark[b->typed_id] = 1;
        if (!top) top = b;
        const ufbx_node *a = b;
        while (a && top && a != top) {
            if (a->node_depth >= top->node_depth) a = a->parent;
            else top = top->parent;
        }
    }
    if (!top) return 0;
    for (size_t i = 0; i < skin->clusters.count; i++) {
        const ufbx_node *b = skin->clusters.data[i]->bone_node;
        for (; b && b != top; b = b->parent) mark[b->typed_id] = 1;
    }
    /* Two trees of bones below a node that is no bone: that node holds them together, unless it is the scene itself. */
    if (!top->is_root) mark[top->typed_id] = 1;
    uint32_t joints = 0;
    for (size_t i = 0; i < n; i++) {
        if (mark[i]) mark[i] = ++joints;
    }
    if (joints > MAX_JOINTS) o->error = "a skin has more than 65535 joints";
    return joints;
}

static void put_matrix(Out *o, const ufbx_matrix *m) {
    for (int c = 0; c < 4; c++) {
        put_f32(o, m->cols[c].x);
        put_f32(o, m->cols[c].y);
        put_f32(o, m->cols[c].z);
        put_f32(o, c == 3 ? 1 : 0);
    }
}

static void put_skin(Out *o, const ufbx_scene *scene, const ufbx_mesh *mesh, const ufbx_skin_deformer *skin, uint32_t *mark) {
    uint32_t joints = collect_joints(o, scene, skin, mark);
    put_str(o, skin->name);
    put_u32(o, joints);
    for (size_t i = 0; i < scene->nodes.count; i++) {
        if (mark[i]) put_u32(o, i - 1);
    }
    const ufbx_node *shown = mesh->instances.count ? mesh->instances.data[0] : NULL;
    for (size_t i = 0; i < scene->nodes.count; i++) {
        if (!mark[i]) continue;
        const ufbx_node *node = scene->nodes.data[i];
        const ufbx_skin_cluster *of = NULL;
        for (size_t k = 0; k < skin->clusters.count && !of; k++) {
            if (skin->clusters.data[k]->bone_node == node) of = skin->clusters.data[k];
        }
        ufbx_matrix m;
        if (of) {
            m = of->geometry_to_bone;
        } else { /* no weights: where it stands now */
            m = ufbx_matrix_invert(&node->node_to_world);
            if (shown) m = ufbx_matrix_mul(&m, &shown->geometry_to_world);
        }
        put_matrix(o, &m);
    }
}

typedef struct {
    uint16_t joint[4];
    float weight[4];
} Influence;

/* The four largest weights of every vertex, adding up to 1. */
static void influences(Out *o, const ufbx_mesh *mesh, const ufbx_skin_deformer *skin, const uint32_t *mark, Influence *out) {
    for (size_t v = 0; v < mesh->num_vertices; v++) {
        double best[4] = {0, 0, 0, 0};
        uint32_t joint[4] = {0, 0, 0, 0};
        if (v < skin->vertices.count) {
            ufbx_skin_vertex sv = skin->vertices.data[v];
            for (uint32_t k = 0; k < sv.num_weights; k++) {
                ufbx_skin_weight w = skin->weights.data[sv.weight_begin + k];
                const ufbx_node *bone = skin->clusters.data[w.cluster_index]->bone_node;
                if (!bone || !(w.weight > 0)) continue;
                double weight = w.weight;
                uint32_t j = mark[bone->typed_id] - 1;
                for (int s = 0; s < 4; s++) {
                    if (weight > best[s]) {
                        double tw = best[s];
                        uint32_t tj = joint[s];
                        best[s] = weight;
                        joint[s] = j;
                        weight = tw;
                        j = tj;
                    }
                }
            }
        }
        double sum = best[0] + best[1] + best[2] + best[3];
        if (!(sum > 0)) best[0] = sum = 1; /* a vertex no bone moves follows the first joint */
        for (int s = 0; s < 4; s++) {
            out[v].joint[s] = (uint16_t)joint[s];
            out[v].weight[s] = number(o, best[s] / sum);
        }
    }
}

/* ------------------------------------------------------------------ meshes */

static void put_primitive(Out *o, const ufbx_mesh *mesh, const ufbx_mesh_part *part, int32_t material, const Influence *inf) {
    size_t corners = part->num_triangles * 3;
    size_t tri_cap = mesh->max_face_triangles * 3;
    uint32_t *tri = (uint32_t *)take(o, tri_cap, 4);
    float *pos = (float *)take(o, corners, 12);
    float *nrm = (float *)take(o, corners, 12);
    float *uv = (float *)take(o, corners, 8);
    Influence *skin = inf ? (Influence *)take(o, corners, sizeof(Influence)) : NULL;
    uint32_t *idx = (uint32_t *)take(o, corners, 4);
    size_t n = 0;
    for (size_t f = 0; f < part->face_indices.count && !o->error; f++) {
        ufbx_face face = mesh->faces.data[part->face_indices.data[f]];
        size_t got = (size_t)ufbx_triangulate_face(tri, tri_cap, mesh, face) * 3;
        for (size_t k = 0; k < got && n < corners; k++, n++) {
            uint32_t c = tri[k];
            ufbx_vec3 p = ufbx_get_vertex_vec3(&mesh->vertex_position, c);
            ufbx_vec3 q = ufbx_get_vertex_vec3(&mesh->vertex_normal, c);
            double len = __builtin_sqrt(q.x * q.x + q.y * q.y + q.z * q.z);
            double s = len > 0 ? 1 / len : 0;
            pos[3 * n] = number(o, p.x);
            pos[3 * n + 1] = number(o, p.y);
            pos[3 * n + 2] = number(o, p.z);
            nrm[3 * n] = number(o, q.x * s);
            nrm[3 * n + 1] = number(o, q.y * s);
            nrm[3 * n + 2] = number(o, q.z * s);
            if (mesh->vertex_uv.exists) {
                ufbx_vec2 t = ufbx_get_vertex_vec2(&mesh->vertex_uv, c);
                uv[2 * n] = number(o, t.x);
                uv[2 * n + 1] = number(o, 1 - t.y); /* FBX counts v from the bottom of the picture, glTF from the top */
            }
            if (inf) skin[n] = inf[mesh->vertex_indices.data[c]];
        }
    }
    size_t verts = 0;
    if (!o->error && n > 0) {
        ufbx_vertex_stream s[4] = {{pos, n, 12}, {nrm, n, 12}, {uv, n, 8}, {skin, n, sizeof(Influence)}};
        ufbx_error e;
        verts = ufbx_generate_indices(s, inf ? 4 : 3, idx, n, NULL, &e);
        if (e.type != UFBX_ERROR_NONE) o->error = "the vertices could not be joined (out of memory)";
    }
    put_i32(o, material);
    put_u32(o, verts);
    put_u32(o, n);
    put_u32(o, (mesh->vertex_uv.exists ? HAS_UV : 0) | (inf ? HAS_SKIN : 0));
    if (!o->error) {
        put(o, pos, verts * 12);
        put(o, nrm, verts * 12);
        if (mesh->vertex_uv.exists) put(o, uv, verts * 8);
        for (size_t v = 0; inf && v < verts; v++) put(o, skin[v].joint, 8);
        for (size_t v = 0; inf && v < verts; v++) put(o, skin[v].weight, 16);
        put(o, idx, n * 4);
    }
    free(tri);
    free(pos);
    free(nrm);
    free(uv);
    free(skin);
    free(idx);
}

static const ufbx_skin_deformer *skin_of(const ufbx_mesh *mesh) {
    for (size_t i = 0; i < mesh->skin_deformers.count; i++) {
        const ufbx_skin_deformer *d = mesh->skin_deformers.data[i];
        for (size_t k = 0; k < d->clusters.count; k++) {
            if (d->clusters.data[k]->bone_node) return d;
        }
    }
    return NULL;
}

static void put_mesh(Out *o, const ufbx_scene *scene, const ufbx_mesh *mesh, uint32_t *mark) {
    const ufbx_skin_deformer *skin = skin_of(mesh);
    Influence *inf = NULL;
    if (skin) {
        collect_joints(o, scene, skin, mark);
        inf = (Influence *)take(o, mesh->num_vertices, sizeof(Influence));
        if (inf) influences(o, mesh, skin, mark, inf);
    }
    /* The object's name: exporters leave the geometry without one (Maya) or give it a number (Blender, `Crate.001`). */
    put_str(o, mesh->instances.count ? mesh->instances.data[0]->name : mesh->name);
    size_t prims = 0;
    for (size_t i = 0; i < mesh->material_parts.count; i++) prims += mesh->material_parts.data[i].num_triangles > 0;
    put_u32(o, prims);
    for (size_t i = 0; i < mesh->material_parts.count && !o->error; i++) {
        const ufbx_mesh_part *part = &mesh->material_parts.data[i];
        if (part->num_triangles == 0) continue;
        int32_t material = i < mesh->materials.count && mesh->materials.data[i] ? (int32_t)mesh->materials.data[i]->typed_id : -1;
        put_primitive(o, mesh, part, material, skin ? inf : NULL);
    }
    free(inf);
}

/* ------------------------------------------------------------------ clips */

static void put_vec3_keys(Out *o, uint32_t node, uint32_t path, const ufbx_baked_vec3_list *keys, bool constant, double end) {
    size_t n = constant ? 2 : keys->count;
    put_u32(o, node);
    put_u32(o, path);
    put_u32(o, n);
    for (size_t k = 0; k < n; k++) put_f32(o, constant ? (k ? end : 0) : keys->data[k].time);
    for (size_t k = 0; k < n; k++) {
        ufbx_vec3 v = keys->data[constant ? 0 : k].value;
        put_f32(o, v.x);
        put_f32(o, v.y);
        put_f32(o, v.z);
    }
}

static void put_quat_keys(Out *o, uint32_t node, const ufbx_baked_quat_list *keys, bool constant, double end) {
    size_t n = constant ? 2 : keys->count;
    put_u32(o, node);
    put_u32(o, 1);
    put_u32(o, n);
    for (size_t k = 0; k < n; k++) put_f32(o, constant ? (k ? end : 0) : keys->data[k].time);
    for (size_t k = 0; k < n; k++) {
        ufbx_quat q = keys->data[constant ? 0 : k].value;
        put_f32(o, q.x);
        put_f32(o, q.y);
        put_f32(o, q.z);
        put_f32(o, q.w);
    }
}

static void put_clip(Out *o, const ufbx_scene *scene, const ufbx_anim_stack *stack, ufbx_error *error) {
    ufbx_bake_opts opts = {0};
    opts.temp_allocator.memory_limit = MEMORY_LIMIT;
    opts.result_allocator.memory_limit = MEMORY_LIMIT;
    opts.trim_start_time = true;
    ufbx_baked_anim *bake = ufbx_bake_anim(scene, stack->anim, &opts, error);
    if (!bake) {
        o->error = "ufbx";
        return;
    }
    double end = bake->playback_duration > 0 ? bake->playback_duration : bake->key_time_max;
    size_t channels = 0;
    for (size_t i = 0; i < bake->nodes.count; i++) {
        const ufbx_baked_node *b = &bake->nodes.data[i];
        if (b->typed_id == 0) continue; /* the scene's own root, which is no node of the output */
        channels += (b->translation_keys.count > 0) + (b->rotation_keys.count > 0) + (b->scale_keys.count > 0);
    }
    put_str(o, stack->name);
    put_u32(o, channels);
    for (size_t i = 0; i < bake->nodes.count; i++) {
        const ufbx_baked_node *b = &bake->nodes.data[i];
        if (b->typed_id == 0) continue;
        uint32_t node = b->typed_id - 1;
        if (b->translation_keys.count > 0) put_vec3_keys(o, node, 0, &b->translation_keys, b->constant_translation, end);
        if (b->rotation_keys.count > 0) put_quat_keys(o, node, &b->rotation_keys, b->constant_rotation, end);
        if (b->scale_keys.count > 0) put_vec3_keys(o, node, 2, &b->scale_keys, b->constant_scale, end);
    }
    ufbx_free_baked_anim(bake);
}

/* ------------------------------------------------------------------ the file */

static void put_scene(Out *o, const ufbx_scene *scene, ufbx_error *error) {
    uint32_t *mark = (uint32_t *)take(o, scene->nodes.count, 4);
    int32_t *skin_index = (int32_t *)take(o, scene->meshes.count, 4);
    size_t skins = 0;
    for (size_t i = 0; skin_index && i < scene->meshes.count; i++) skin_index[i] = skin_of(scene->meshes.data[i]) ? (int32_t)skins++ : -1;
    put_u32(o, scene->nodes.count - 1);
    for (size_t i = 1; i < scene->nodes.count && !o->error; i++) {
        const ufbx_node *node = scene->nodes.data[i];
        put_str(o, node->name);
        put_i32(o, node->parent ? (int32_t)node->parent->typed_id - 1 : -1);
        put_i32(o, node->mesh ? (int32_t)node->mesh->typed_id : -1);
        put_i32(o, node->mesh ? skin_index[node->mesh->typed_id] : -1);
        ufbx_transform t = node->local_transform;
        put_f64(o, t.translation.x);
        put_f64(o, t.translation.y);
        put_f64(o, t.translation.z);
        put_f64(o, t.rotation.x);
        put_f64(o, t.rotation.y);
        put_f64(o, t.rotation.z);
        put_f64(o, t.rotation.w);
        put_f64(o, t.scale.x);
        put_f64(o, t.scale.y);
        put_f64(o, t.scale.z);
    }
    put_u32(o, scene->meshes.count);
    for (size_t i = 0; i < scene->meshes.count && !o->error; i++) put_mesh(o, scene, scene->meshes.data[i], mark);
    put_u32(o, skins);
    for (size_t i = 0; i < scene->meshes.count && !o->error; i++) {
        if (skin_index[i] >= 0) put_skin(o, scene, scene->meshes.data[i], skin_of(scene->meshes.data[i]), mark);
    }
    put_u32(o, scene->anim_stacks.count);
    for (size_t i = 0; i < scene->anim_stacks.count && !o->error; i++) put_clip(o, scene, scene->anim_stacks.data[i], error);
    put_u32(o, scene->materials.count);
    for (size_t i = 0; i < scene->materials.count; i++) put_str(o, scene->materials.data[i]->name);
    size_t pictures = 0;
    for (size_t i = 0; i < scene->videos.count; i++) pictures += scene->videos.data[i]->content.size > 0;
    put_u32(o, pictures);
    for (size_t i = 0; i < scene->videos.count; i++) {
        const ufbx_video *v = scene->videos.data[i];
        if (v->content.size == 0) continue;
        put_str(o, v->name);
        put_u32(o, v->content.size);
        put(o, v->content.data, v->content.size);
    }
    free(mark);
    free(skin_index);
}

static void say(char *message, size_t cap, const char *a, size_t na, const char *b, size_t nb) {
    size_t n = 0;
    for (size_t i = 0; i < na && n + 1 < cap; i++) message[n++] = a[i];
    for (size_t i = 0; i < nb && n + 1 < cap; i++) message[n++] = b[i];
    message[n] = 0;
}

/* Turning centimetres into metres can scale the geometry or the nodes. Which one leaves plain numbers depends on the program
   that wrote the file: Maya and 3ds Max write vertices in centimetres and nodes of scale 1, Blender vertices in metres and
   nodes of scale 100. Given the scene with its geometry scaled: would scaling the nodes leave the topmost ones closer to 1? */
static bool nodes_carry_unit(const ufbx_scene *scene) {
    double unit = scene->settings.original_unit_meters;
    int count = 0, votes = 0;
    if (!(unit > 0)) return false;
    for (size_t i = 0; i < scene->root_node->children.count && count < 64; i++) {
        ufbx_vec3 s = scene->root_node->children.data[i]->local_transform.scale;
        double v = __builtin_fabs(s.x * s.y * s.z);
        if (!(v > 1e-12 && v < 1e12)) continue;
        /* one vote each: is this node's scale nearer to 1 / unit than to 1? In cubes, to need no root: v against 1 and unit^-3 */
        double back = v * unit * unit * unit;
        votes += (back > 1 ? back : 1 / back) < (v > 1 ? v : 1 / v) ? 1 : -1;
        count++;
    }
    return votes > 0;
}

/* The flat buffer of the `size` bytes at `data` (release it with ludens_fbx_free) and its length in `*out_size`; or NULL and
   a zero-terminated reason in `message`. */
uint8_t *ludens_fbx_read(const uint8_t *data, size_t size, size_t *out_size, char *message, size_t message_cap) {
    ufbx_load_opts opts = {0};
    opts.temp_allocator.memory_limit = MEMORY_LIMIT;
    opts.result_allocator.memory_limit = MEMORY_LIMIT;
    opts.file_format = UFBX_FILE_FORMAT_FBX;
    opts.generate_missing_normals = true;
    opts.clean_skin_weights = true;
    opts.node_depth_limit = 512;
    opts.target_axes = ufbx_axes_right_handed_y_up;
    opts.target_unit_meters = 1;
    opts.space_conversion = UFBX_SPACE_CONVERSION_MODIFY_GEOMETRY;
    opts.geometry_transform_handling = UFBX_GEOMETRY_TRANSFORM_HANDLING_MODIFY_GEOMETRY;
    opts.inherit_mode_handling = UFBX_INHERIT_MODE_HANDLING_COMPENSATE;
    ufbx_error error = {0};
    *out_size = 0;
    ufbx_scene *scene = ufbx_load_memory(data, size, &opts, &error);
    if (!scene) {
        say(message, message_cap, error.description.data, error.description.length, error.info, 0);
        return NULL;
    }
    if (nodes_carry_unit(scene)) {
        opts.space_conversion = UFBX_SPACE_CONVERSION_ADJUST_TRANSFORMS;
        ufbx_scene *again = ufbx_load_memory(data, size, &opts, &error);
        if (again) {
            ufbx_free_scene(scene);
            scene = again;
        }
    }
    Out out = {0};
    put_scene(&out, scene, &error);
    ufbx_free_scene(scene);
    if (out.error) {
        if (strcmp(out.error, "ufbx") == 0) {
            static const char of_clip[] = "an animation: ";
            say(message, message_cap, of_clip, sizeof of_clip - 1, error.description.data, error.description.length);
        } else {
            say(message, message_cap, out.error, strlen(out.error), "", 0);
        }
        free(out.data);
        return NULL;
    }
    *out_size = out.len;
    return out.data;
}

void ludens_fbx_free(uint8_t *data) { free(data); }
