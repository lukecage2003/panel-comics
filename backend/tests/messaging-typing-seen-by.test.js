'use strict';
// D-148 (migration 27) : « … griffonne » (quelqu'un écrit) et « Vu par » détaillé dans les groupes. Base PGlite locale.
const test = require('node:test');
const assert = require('node:assert/strict');
const H = require('./harness');
const R = require('../../domains/community/dm-ratchet');

const ALEX = H.USER_A, BOB = H.USER_B, DAN = '55555555-5555-4555-8555-555555555555';
let db;
const q1 = async (sql, p) => (await db.query(sql, p)).rows[0];
const r = async (sql, p) => (await q1(sql + ' r', p)).r;
const as = uid => H.asUser(db, uid);
test.before(async () => {
  db = await H.freshDb();
  await H.createUsers(db, ALEX, BOB, DAN);
  for (const [u, h] of [[ALEX, 'alex'], [BOB, 'bob'], [DAN, 'dan']]) {
    await as(u); await db.query('select api.community_join($1, $2, true)', [h, 1985]);
    const id = await R.createIdentity(), pre = await R.createPrekeys(id, 1, 1);
    await db.query('select api.dm_bundle_publish($1, $2, 1, $3, $4, $5)', [pre.bundle.ik, pre.bundle.sik, pre.bundle.spk, pre.bundle.spkSig, JSON.stringify(pre.bundle.opk)]);
  }
});
test.after(async () => { if (db) await db.close(); });

test('« griffonne » : visible par l\'autre seulement, réciproque, réservé aux membres du fil', async () => {
  await as(ALEX);
  const conv = await r("select api.dm_open('bob')");
  assert.deepEqual((await r('select api.thread_state($1)', [conv.id])).typing, []);
  await as(BOB); assert.equal((await r('select api.typing_ping($1)', [conv.id])).typing, true);
  assert.deepEqual((await r('select api.thread_state($1)', [conv.id])).typing, [], 'on ne se voit pas écrire soi-même');
  await as(ALEX); assert.deepEqual((await r('select api.thread_state($1)', [conv.id])).typing, ['bob']);
  // Un signal de plus de 8 s ne compte plus
  await H.asAdmin(db); await db.query("update messaging.typing set at = now() - interval '9 seconds'");
  await as(ALEX); assert.deepEqual((await r('select api.thread_state($1)', [conv.id])).typing, []);
  // Réciproque : qui coupe ses accusés ne signale rien et ne voit rien
  await as(BOB); await db.query('select api.dm_receipts_set(false)');
  assert.equal((await r('select api.typing_ping($1)', [conv.id])).typing, false);
  await as(ALEX); await db.query('select api.typing_ping($1)', [conv.id]);
  await as(BOB); assert.deepEqual((await r('select api.thread_state($1)', [conv.id])).typing, []);
  await db.query('select api.dm_receipts_set(true)');
  // Hors du fil : refusé ; anonyme : refusé
  await as(DAN); await assert.rejects(db.query('select api.typing_ping($1)', [conv.id]), /not_found/);
  await H.asAnon(db); await assert.rejects(db.query('select api.typing_ping($1)', [conv.id]), /permission denied/);
});

test('groupe : « Vu par » donne le pseudo et l\'heure de chaque lecteur', async () => {
  await as(ALEX);
  const g = await r("select api.group_create('Club', $1)", [['bob', 'dan']]);
  await as(BOB); await db.query('select api.group_respond($1, true)', [g.id]);
  await as(DAN); await db.query('select api.group_respond($1, true)', [g.id]);
  await as(BOB); await db.query('select api.inbox_mark_read($1, 0)', [g.id]);
  await as(ALEX);
  const st = await r('select api.thread_state($1)', [g.id]);
  assert.deepEqual(st.seen.map(x => [x.handle, !!x.at]), [['bob', true]], 'aucun message encore : le repère reste à 0, mais le lecteur est nommé');
  await as(DAN); await db.query('select api.typing_ping($1)', [g.id]);
  await as(ALEX); assert.deepEqual((await r('select api.thread_state($1)', [g.id])).typing, ['dan']);
});
