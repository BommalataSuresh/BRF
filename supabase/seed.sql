-- Resident Hub – base data (used in both staging and production).
-- Run once after the migrations.

-- 28 flats: floors 1–7, flats x01–x04
insert into public.flats (id, rooms, area_sqm, payment_ref)
select f * 100 + n,
       case n when 1 then 4 when 2 then 3 when 3 then 2 else 1 end,
       case n when 1 then 82.0 when 2 then 68.0 when 3 then 45.5 else 36.0 end,
       '7' || lpad((f * 100 + n)::text, 4, '0')
from generate_series(1, 7) f, generate_series(1, 4) n
on conflict (brf_id, id) do nothing;

insert into public.time_slots (id, name_en, name_sv, start_time, end_time) values
  (1, 'Morning',   'Förmiddag',   '08:00', '12:00'),
  (2, 'Afternoon', 'Eftermiddag', '12:00', '17:00'),
  (3, 'Evening',   'Kväll',       '17:00', '21:00')
on conflict (brf_id, id) do nothing;

insert into public.app_settings (key, value) values
  ('laundry', '{"open": true, "days_ahead": 30, "per_week": 3, "cancel_hours": 2, "grace_minutes": 20}'),
  ('fees', '{"due_day": "last", "bankgiro": "5050-1055", "recipient": "Brf Lindgården", "autogiro": true, "treasurer_email": "kassor@residenthub.se"}'),
  ('building', '{"name": "Brf Lindgården", "address": "Lindgatan 12, 112 34 Stockholm", "org_number": "769600-0000", "built": 1962, "floors": 7, "flats": 28}')
on conflict (brf_id, key) do nothing;

insert into public.laundry_machines (name, kind, sort) values
  ('Washer 1', 'washer', 1),
  ('Washer 2', 'washer', 2),
  ('Dryer 1', 'dryer', 3),
  ('Drying cabinet', 'drying_cabinet', 4);

insert into public.fee_rates (valid_from, sek_per_sqm, change_pct, note) values
  ('2025-01-01', 60.10, null, 'Fee for 2025'),
  ('2026-01-01', 62.50, 4.00, 'Increase decided by the board to cover higher energy and interest costs');

insert into public.contacts (kind, name, description, phone, url, sort) values
  ('emergency', 'Emergency (police, fire, ambulance)', 'Life-threatening situations', '112', null, 1),
  ('emergency', 'Property emergency service (jour)', 'Water leaks, power cuts and lock problems outside office hours', '08-123 456 00', null, 2),
  ('emergency', 'Healthcare advice', 'Medical advice around the clock', '1177', 'https://www.1177.se', 3),
  ('emergency', 'Police non-emergency', 'Report a crime that is not urgent', '114 14', null, 4),
  ('other', 'Property manager', 'Fault reports in your flat and common areas, weekdays 08–16', '08-123 456 10', null, 1),
  ('other', 'Caretaker (fastighetsskötare)', 'Daily maintenance, keys and tags', '08-123 456 20', null, 2),
  ('other', 'Waste collection', 'Bulky waste and recycling questions', '08-123 456 30', null, 3);

insert into public.info_pages (slug, kind, title_en, title_sv, body_en, body_sv, sort) values
('laundry-rules', 'rules', 'Laundry room rules', 'Trivselregler för tvättstugan',
 E'- Book your time in the app. Sessions: 08–12, 12–17 and 17–21.\n- One session per flat per day and three per week. You can book up to 30 days ahead.\n- Cancel at least 2 hours before your time so someone else can use it.\n- Check in at the laundry room sign within 20 minutes of the start, or the time is released to others.\n- Clean the lint filter and wipe the machines when you finish.\n- Leave the room by the end of your session.',
 E'- Boka din tid i appen. Passen är 08–12, 12–17 och 17–21.\n- Ett pass per lägenhet och dag och tre per vecka. Du kan boka upp till 30 dagar framåt.\n- Avboka senast 2 timmar före så att någon annan kan använda tiden.\n- Checka in vid skylten i tvättstugan inom 20 minuter från start, annars släpps tiden till andra.\n- Rengör luddfiltret och torka av maskinerna när du är klar.\n- Lämna tvättstugan när ditt pass slutar.', 1),
('house-rules', 'rules', 'House rules', 'Ordningsregler',
 E'- Quiet hours are 22:00–07:00 on weekdays and 23:00–09:00 at weekends.\n- Tell your neighbours in the flat chat before renovation work. Drilling is allowed weekdays 08–19 and weekends 10–16.\n- Keep stairwells free from prams, bikes and shoes (fire safety).\n- Smoking is not allowed in common areas or on the balconies facing the courtyard.\n- Sort food waste, paper and plastic in the waste room.',
 E'- Tyst tid är 22.00–07.00 vardagar och 23.00–09.00 helger.\n- Meddela grannarna i lägenhetschatten före renoveringar. Borrning är tillåten vardagar 08–19 och helger 10–16.\n- Håll trapphuset fritt från barnvagnar, cyklar och skor (brandsäkerhet).\n- Rökning är inte tillåten i gemensamma utrymmen eller på balkonger mot gården.\n- Sortera matavfall, papper och plast i soprummet.', 2),
('app-guide', 'guide', 'How to use Resident Hub', 'Så använder du Resident Hub',
 E'1. Book laundry under Laundry → Book a slot. Choose a day, then a session.\n2. At the laundry room, scan the sign with your phone camera or hold your phone to the NFC tag to check in.\n3. Contact another flat under Messages → New conversation. Only your flat number is shown.\n4. Read notices and answer meeting invitations under Community.\n5. Turn on push notifications under Settings → Notifications to get reminders on your lock screen.',
 E'1. Boka tvättid under Tvätt → Boka tid. Välj dag och sedan pass.\n2. I tvättstugan skannar du skylten med mobilkameran eller håller mobilen mot NFC-taggen för att checka in.\n3. Kontakta en annan lägenhet under Meddelanden → Ny konversation. Bara ditt lägenhetsnummer visas.\n4. Läs anslag och svara på mötesinbjudningar under Gemenskap.\n5. Slå på pushnotiser under Inställningar → Notiser för att få påminnelser på låsskärmen.', 3),
('building', 'building', 'About the building', 'Om huset',
 E'Brf Lindgården is a housing cooperative with 28 flats on seven floors, built in 1962 and renovated in 2019 (new pipes and windows).\n\n**Common areas**\n- Laundry room: basement, door B. Two washers, one dryer and a drying cabinet.\n- Bike room and storage: basement, door A. Each flat has a numbered storage unit.\n- Waste room: courtyard, next to the bike stands.\n- Community room: ground floor, can be booked by residents through the board.\n\n**Heating and water**\nDistrict heating. Contact the property manager if a radiator is cold.',
 E'Brf Lindgården är en bostadsrättsförening med 28 lägenheter på sju våningar, byggd 1962 och renoverad 2019 (stambyte och nya fönster).\n\n**Gemensamma utrymmen**\n- Tvättstuga: källaren, dörr B. Två tvättmaskiner, en torktumlare och ett torkskåp.\n- Cykelrum och förråd: källaren, dörr A. Varje lägenhet har ett numrerat förråd.\n- Soprum: på gården, bredvid cykelställen.\n- Föreningslokal: bottenvåningen, kan bokas via styrelsen.\n\n**Värme och vatten**\nFjärrvärme. Kontakta förvaltaren om ett element är kallt.', 4),
('privacy', 'privacy', 'Privacy policy', 'Integritetspolicy',
 E'Brf Lindgården is the data controller (personuppgiftsansvarig) for Resident Hub.\n\n**What we store:** your name, email, flat number, role, laundry bookings, meeting answers, messages and settings. We never store personal identity numbers.\n\n**Why:** to run the laundry booking, building communication and contact between flats.\n\n**Who sees what:** other residents see that a laundry time is taken, never by whom. Chats show your flat number, not your name. Payment records are visible only to the treasurer.\n\n**How long:** when you move out, your account is deactivated at once and personal data is removed after 30 days. Old bookings stay linked to the flat only.\n\n**Where:** data is stored in the EU.\n\n**Cookies:** only essential cookies for signing in. No tracking.\n\n**Your rights:** contact the board to see, correct or delete your data.',
 E'Brf Lindgården är personuppgiftsansvarig för Resident Hub.\n\n**Vad vi sparar:** ditt namn, din e-post, ditt lägenhetsnummer, din roll, tvättbokningar, mötessvar, meddelanden och inställningar. Vi sparar aldrig personnummer.\n\n**Varför:** för att sköta tvättbokningen, informationen i huset och kontakten mellan lägenheter.\n\n**Vem ser vad:** andra boende ser att en tvättid är bokad, aldrig av vem. Chattar visar ditt lägenhetsnummer, inte ditt namn. Betalningsuppgifter visas bara för kassören.\n\n**Hur länge:** när du flyttar inaktiveras kontot direkt och personuppgifter tas bort efter 30 dagar. Gamla bokningar finns kvar kopplade till lägenheten.\n\n**Var:** uppgifterna lagras inom EU.\n\n**Cookies:** bara nödvändiga cookies för inloggning. Ingen spårning.\n\n**Dina rättigheter:** kontakta styrelsen för att se, rätta eller radera dina uppgifter.', 5)
on conflict (brf_id, slug) do nothing;
