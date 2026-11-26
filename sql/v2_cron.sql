-- run the ESPN feed and the draft clock every minute
select cron.unschedule(jobid) from cron.job where jobname = 'ff-tick';
select cron.schedule('ff-tick', '* * * * *', 'select public.espn_tick(); select public.draft_sweep();');
