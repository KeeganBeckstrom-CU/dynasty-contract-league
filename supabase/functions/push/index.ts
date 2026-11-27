// Sends queued Web Push notifications. Called every minute by the database (push_kick) when the queue has work.
// The VAPID key pair is created here on first run and kept in the vapid_keys table, so no key is ever pasted anywhere.
import webpush from "npm:web-push@3.6.7";
import postgres from "npm:postgres@3.4.4";

const sql = postgres(Deno.env.get("SUPABASE_DB_URL")!, { prepare: false, max: 1 });
const SITE = "https://keeganbeckstrom-cu.github.io/dynasty-contract-league/";

Deno.serve(async () => {
  try {
    let [k] = await sql`select public_key, private_key from vapid_keys where id = 1`;
    if (!k) {
      const v = webpush.generateVAPIDKeys();
      await sql`insert into vapid_keys(id, public_key, private_key) values (1, ${v.publicKey}, ${v.privateKey}) on conflict (id) do nothing`;
      [k] = await sql`select public_key, private_key from vapid_keys where id = 1`;
    }
    webpush.setVapidDetails(SITE, k.public_key, k.private_key);

    const jobs = await sql`update push_queue set sent_at = now()
      where id in (select id from push_queue where sent_at is null order by id limit 200 for update skip locked)
      returning id, user_id, title, body, url`;
    let sent = 0, dropped = 0;
    for (const j of jobs) {
      const subs = await sql`select endpoint, p256dh, auth from push_subs where user_id = ${j.user_id}`;
      for (const s of subs) {
        try {
          await webpush.sendNotification({ endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } },
            JSON.stringify({ title: j.title, body: j.body, url: SITE + (j.url || "") }), { TTL: 3600 });
          sent++;
        } catch (e) {
          const code = (e as { statusCode?: number }).statusCode;
          if (code === 404 || code === 410) { await sql`delete from push_subs where endpoint = ${s.endpoint}`; dropped++; }
        }
      }
    }
    return Response.json({ ok: true, jobs: jobs.length, sent, dropped, key: !!k });
  } catch (e) {
    return Response.json({ ok: false, error: String(e) }, { status: 500 });
  }
});
