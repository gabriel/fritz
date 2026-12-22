-- Populate a freshly initialized projects.sqlite; disposable test profiles only.
.bail on
PRAGMA foreign_keys = ON;
BEGIN IMMEDIATE;
INSERT INTO projects(id, name, created_at, configuration)
VALUES ('10000000-0000-4000-8000-000000000001', 'Large workspace', 1, '{}');
INSERT INTO threads(id, project_id, title, next_sequence, created_at, updated_at, session)
VALUES ('00000000-0000-0000-0000-000000000002', '10000000-0000-4000-8000-000000000001',
        'Large chat', 100001, 1, 1, 1);
INSERT INTO preferences VALUES ('00000000-0000-0000-0000-000000000002',
    '{"draft":"Fixture draft","effort":"medium","speed":"standard"}');

WITH RECURSIVE n(x) AS (VALUES(1) UNION ALL SELECT x+1 FROM n WHERE x<100000)
INSERT INTO entries(thread_id,sequence,id,turn_id,role,status,preview,body_bytes,created_at)
SELECT '00000000-0000-0000-0000-000000000002', x,
       printf('20000000-0000-4000-8000-%012d', x), printf('30000000-0000-4000-8000-%012d', (x+1)/2),
       CASE x%2 WHEN 1 THEN 'user' ELSE 'assistant' END,1,
       printf('Fixture message %d',x), length(printf('Fixture message %d',x)),1 FROM n;

INSERT INTO bodies SELECT id,0,preview FROM entries WHERE sequence <> 100000;
WITH RECURSIVE n(x) AS (VALUES(0) UNION ALL SELECT x+1 FROM n WHERE x<15)
INSERT INTO bodies SELECT '20000000-0000-4000-8000-000000100000', x,
    replace(hex(zeroblob(32768)), '0', 'x') FROM n;
UPDATE entries SET preview = replace(hex(zeroblob(2560)), '0', 'x'),
    body_bytes = 1048576, tool_count = 1
WHERE sequence = 100000;
INSERT INTO tools(entry_id,call_id,name,summary,arguments,result,success)
VALUES ('20000000-0000-4000-8000-000000100000','fixture-tool','read_file','Read fixture.txt','{}',
        replace(hex(zeroblob(16000)), '0', 'y'),1);
COMMIT;
