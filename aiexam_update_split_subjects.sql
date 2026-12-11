begin;

insert into ax.subjects (id, name, sort) values
  ('real-estate-intro', '부동산학개론1', 1),
  ('real-estate-intro-2', '부동산학개론2', 2),
  ('real-estate-law', '부동산민법1', 3),
  ('real-estate-law-2', '부동산민법2', 4),
  ('real-estate-public-law', '부동산공법1', 6),
  ('real-estate-public-law-2', '부동산공법2', 7)
on conflict (id) do update set name = excluded.name, sort = excluded.sort;

update ax.subjects as subject
set sort = ordering.sort
from (values
  ('real-estate-intro', 1),
  ('real-estate-intro-2', 2),
  ('real-estate-law', 3),
  ('real-estate-law-2', 4),
  ('brokerage-practice', 5),
  ('real-estate-public-law', 6),
  ('real-estate-public-law-2', 7),
  ('public-notice-law', 8),
  ('real-estate-tax', 9),
  ('appraisal-theory', 10)
) as ordering(id, sort)
where subject.id = ordering.id;

commit;
