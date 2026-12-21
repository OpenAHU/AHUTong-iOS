CREATE VIEW IF NOT EXISTS alpha_single_recipient AS SELECT id FROM installs WHERE (SELECT COUNT(*) FROM installs)=1 AND 'campus' IN (SELECT value FROM json_each(channels));
