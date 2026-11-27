-- scheduled jobs
select cron.unschedule(jobid) from cron.job where jobname in ('ff-tick','ff-rosters','ff-refresh','ff-alerts');
select cron.schedule('ff-tick', '* * * * *', 'select public.espn_tick(); select public.draft_sweep(); select public.push_kick();');
select cron.schedule('ff-rosters', '7 9 * * *', 'select public.espn_queue_rosters();');      -- 4:07am Eastern: pull all 32 rosters
select cron.schedule('ff-refresh', '17 9 * * *', 'select public.finish_player_refresh();');  -- 10 min later: stats, free agents, prices
select cron.schedule('ff-alerts', '30 * * * *', 'select public.lineup_alerts();');            -- hourly lineup checks
