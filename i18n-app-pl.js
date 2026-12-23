// Polish for the logged-in app (stage 1: the daily worker screens).
// Written by Claude, not by a native speaker. Have a Polish speaker check it before relying on it.
(function () {
  var MON = { Jan: 'sty', Feb: 'lut', Mar: 'mar', Apr: 'kwi', May: 'maj', Jun: 'cze', Jul: 'lip', Aug: 'sie', Sep: 'wrz', Oct: 'paź', Nov: 'lis', Dec: 'gru' };
  var MONFULL = { January: 'styczeń', February: 'luty', March: 'marzec', April: 'kwiecień', May: 'maj', June: 'czerwiec', July: 'lipiec', August: 'sierpień', September: 'wrzesień', October: 'październik', November: 'listopad', December: 'grudzień' };
  var WD = { Mon: 'pon.', Tue: 'wt.', Wed: 'śr.', Thu: 'czw.', Fri: 'pt.', Sat: 'sob.', Sun: 'niedz.' };
  function many(n, one, few, lots) {
    n = Number(n); var m10 = n % 10, m100 = n % 100;
    if (n === 1) return one;
    if (m10 >= 2 && m10 <= 4 && !(m100 >= 12 && m100 <= 14)) return few;
    return lots;
  }
  function clock(h, m, ap) {
    h = Number(h) % 12; if (ap === 'pm') h += 12;
    return h + ':' + (m || '00');
  }
  // Dates, times, "3 days", "Mon–Fri" and mixtures of these. Returns null if anything else is in the text.
  function sub(text) {
    var t = text, ok = true;
    var rest = t
      .replace(/\b(\d+) (days?|weeks?)\b/g, '')
      .replace(/\b(Mon|Tue|Wed|Thu|Fri|Sat|Sun)\b/g, '')
      .replace(/\b(January|February|March|April|May|June|July|August|September|October|November|December|Jan|Feb|Mar|Apr|Jun|Jul|Aug|Sep|Oct|Nov|Dec)\b/g, '')
      .replace(/\b\d{1,2}(:\d\d)?(am|pm)\b/g, '')
      .replace(/\b(to|and)\b/g, '')
      .replace(/[\d\s•·,–\-()\n:]/g, '');
    if (rest !== '' || !/[A-Za-z0-9]/.test(t) || !/(\d|Mon|Tue|Wed|Thu|Fri|Sat|Sun)/.test(t)) return null;
    t = t.replace(/\b(\d+) days?\b/g, function (_, n) { return n + ' ' + (Number(n) === 1 ? 'dzień' : 'dni'); })
         .replace(/\b(\d+) weeks?\b/g, function (_, n) { return n + ' ' + many(n, 'tydzień', 'tygodnie', 'tygodni'); })
         .replace(/\b(January|February|March|April|May|June|July|August|September|October|November|December) (\d{4})\b/g, function (_, mo, y) { return MONFULL[mo] + ' ' + y; })
         .replace(/\b(Mon|Tue|Wed|Thu|Fri|Sat|Sun)\b/g, function (d) { return WD[d]; })
         .replace(/\b(Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)\b/g, function (mo) { return MON[mo]; })
         .replace(/\b(\d{1,2})(?::(\d\d))?(am|pm)\b/g, function (_, h, m, ap) { return clock(h, m, ap); })
         .replace(/\bto\b/g, 'do').replace(/\band\b/g, 'i');
    return t;
  }
  function wholeDate(m) { return sub(m[0]); }
  function money(v) { return '£' + String(v).replace('.', ','); }
  var PAID = { weekly: 'co tydzień', fortnightly: 'co dwa tygodnie', monthly: 'co miesiąc' };

  var exact = {"Dismiss": "Odrzuć", 
    // menu, header
    'Home': 'Start', 'My Shifts': 'Moje zmiany', 'Messages': 'Wiadomości', 'Profile': 'Profil', 'Notifications': 'Powiadomienia', 'Settings': 'Ustawienia',
    'Back': 'Wstecz', 'Go back': 'Wróć', 'Done': 'Gotowe', 'Cancel': 'Anuluj', 'Close': 'Zamknij', 'Save': 'Zapisz', 'Send': 'Wyślij', 'Remove': 'Usuń', 'Open': 'Otwórz', 'Edit': 'Edytuj',
    'Delete': 'Usuń', 'View': 'Zobacz', 'Reset': 'Resetuj', 'Not now': 'Nie teraz', 'Today': 'Dzisiaj', 'Yesterday': 'Wczoraj', 'Yes': 'Tak', 'No': 'Nie', 'Zoom': 'Powiększenie',
    'Move and zoom': 'Przesuń i powiększ', 'Show password': 'Pokaż hasło', 'Decline': 'Odrzuć', 'Reason': 'Powód', 'Message': 'Napisz', 'Call': 'Zadzwoń', 'Search': 'Szukaj',
    'Day': 'Dzień', 'Month': 'Miesiąc', 'Year': 'Rok', 'Last month': 'Poprzedni miesiąc', 'Next month': 'Następny miesiąc', 'Start': 'Rozpocznij', 'Locked': 'Zablokowane',
    // welcome and score
    'Welcome back,': 'Witaj ponownie,', 'Reliability Score': 'Rzetelność', 'None': 'Brak', 'No history yet': 'Brak historii', 'Score': 'Wynik',
    'Reliability Score. Tap to see how it works.': 'Wskaźnik rzetelności. Dotknij, aby zobaczyć, jak działa.',
    'Completed shift: +5 (up to 100)': 'Ukończona zmiana: +5 (maks. 100)', 'Cancel the day before or later: −10': 'Anulowanie dzień wcześniej lub później: −10',
    'Not turning up: −15': 'Niestawienie się: −15', 'Approved emergencies and agency cancellations never count.': 'Zatwierdzone nagłe sytuacje i odwołania przez agencję nigdy się nie liczą.',
    'It starts at 100.': 'Zaczyna się od 100.', 'How my score works ▾': 'Jak działa mój wskaźnik ▾', 'How my score works ▴': 'Jak działa mój wskaźnik ▴',
    // home
    'Search for shifts...': 'Szukaj zmian...', 'Search for shifts': 'Szukaj zmian', 'Search all shifts': 'Szukaj we wszystkich zmianach', 'Search messages': 'Szukaj w wiadomościach',
    'All Filters': 'Wszystkie filtry', 'Nearby': 'W pobliżu', 'Date': 'Data', 'Role': 'Rola', 'Available Shifts': 'Dostępne zmiany', 'See all': 'Zobacz wszystkie', 'All shifts': 'Wszystkie zmiany',
    'Minimum pay per hour, £': 'Minimalna stawka za godzinę, £', 'Town or postcode': 'Miasto lub kod pocztowy', 'e.g. Barking or IG11': 'np. Barking lub IG11',
    'Starting on or after': 'Zaczyna się w dniu lub po', 'Job role': 'Stanowisko', 'Any role': 'Dowolne stanowisko',
    'Got your CSCS card?': 'Masz kartę CSCS?', 'Find your first construction shift with SiteUnion.': 'Znajdź swoją pierwszą zmianę na budowie w SiteUnion.',
    'Browse Shifts': 'Przeglądaj zmiany', 'Stop chasing agencies': 'Koniec z gonieniem za agencjami', 'See available construction shifts in one place.': 'Wszystkie dostępne zmiany na budowach w jednym miejscu.',
    'Complete your profile': 'Uzupełnij profil', 'Add your area, job roles and minimum rate.': 'Dodaj swoją okolicę, stanowiska i minimalną stawkę.', 'Go to Profile': 'Przejdź do profilu',
    'Offers for you': 'Oferty dla Ciebie',
    // cards and shift screen
    'Full': 'Pełne', 'Not open yet': 'Jeszcze niedostępne', 'Direct offer': 'Oferta bezpośrednia', 'Cancelled': 'Odwołane', 'Finished': 'Zakończone', 'Free': 'Bezpłatnie',
    'Booked ✓': 'Rezerwacja ✓', 'Quick book': 'Rezerwuj', 'See details ›': 'Szczegóły ›', 'See details': 'Szczegóły', 'Book': 'Zarezerwuj', 'Not available': 'Niedostępne',
    'Book this shift': 'Zarezerwuj tę zmianę', 'Book this shift?': 'Zarezerwować tę zmianę?', 'Quick book this shift?': 'Zarezerwować tę zmianę od razu?',
    'Shift': 'Zmiana', 'PAY': 'STAWKA', 'All': 'Wszystkie', 'WHERE': 'GDZIE', 'WHEN': 'KIEDY', 'CLIENT': 'KLIENT', 'WORK': 'PRACA', 'SAFETY': 'BEZPIECZEŃSTWO', 'EXPENSES': 'KOSZTY', 'YOU NEED': 'POTRZEBUJESZ', 'BOOKED': 'ZAREZERWOWANO',
    'No card needed': 'Karta niewymagana',
    'This agency isn\'t taking new bookings right now. Check back soon.': 'Ta agencja nie przyjmuje teraz nowych rezerwacji. Zajrzyj tu wkrótce.',
    'That shift isn\'t available any more.': 'Ta zmiana nie jest już dostępna.',
    'Add your date of birth first. You do it once, in your Profile.': 'Najpierw dodaj datę urodzenia. Robisz to tylko raz, w Profilu.',
    'Add your right to work photo first. You do it once, in your Profile.': 'Najpierw dodaj zdjęcie dokumentu potwierdzającego prawo do pracy. Robisz to tylko raz, w Profilu.',
    'The agency will see your name, email and profile.': 'Agencja zobaczy Twoje imię i nazwisko, e-mail i profil.',
    ' Careful: you marked some of these dates as days you can\'t work.': ' Uwaga: niektóre z tych dni zaznaczono jako dni, w których nie możesz pracować.',
    ' It starts very soon, so cancelling would count as late.': ' Zaczyna się bardzo niedługo, więc anulowanie będzie liczone jako późne.',
    'Your place is reserved. See My Shifts.': 'Twoje miejsce jest zarezerwowane. Zobacz Moje zmiany.',
    'Cancel this booking?': 'Anulować tę rezerwację?', 'Cancel booking': 'Anuluj rezerwację', 'Booking cancelled.': 'Rezerwacja anulowana.',
    'This is late notice, so it will lower your score unless the agency accepts it as an emergency. Keep your reason short. No medical details needed.': 'To zbyt późne anulowanie, więc obniży Twój wskaźnik, chyba że agencja uzna je za nagłą sytuację. Podaj krótki powód. Nie musisz podawać szczegółów medycznych.',
    'The agency will see your reason. You have given enough notice, so your score stays the same.': 'Agencja zobaczy Twój powód. Anulujesz z odpowiednim wyprzedzeniem, więc Twój wskaźnik się nie zmieni.',
    'Please give a reason.': 'Podaj powód.', 'Is this an emergency?': 'Czy to nagła sytuacja?', 'Yes, illness': 'Tak, choroba', 'Yes, family emergency': 'Tak, nagła sytuacja rodzinna',
    'Yes, something else unexpected': 'Tak, coś innego i nieoczekiwanego',
    // my shifts
    'Place reserved': 'Miejsce zarezerwowane', 'Attendance: completed ✓': 'Obecność: ukończono ✓', 'This counts towards your Reliability Score.': 'Wpływa to na Twój wskaźnik rzetelności.',
    'Attendance: waiting': 'Obecność: oczekuje', 'Attendance: absent': 'Obecność: nieobecność', 'Cancelled by the agency': 'Odwołane przez agencję', 'Removed by the agency': 'Usunięte przez agencję',
    'You cancelled': 'Anulowano przez Ciebie', '‹ Swipe left to remove': '‹ Przesuń w lewo, aby usunąć', 'Remove this cancelled shift from My Shifts': 'Usuń tę odwołaną zmianę z Moich zmian',
    'View messages': 'Zobacz wiadomości',
    'Completed shift': 'Ukończona zmiana', 'Absent': 'Nieobecność', 'Late cancellation': 'Późne anulowanie',
    'Late cancellation, emergency waiting for a decision (not counted)': 'Późne anulowanie, nagła sytuacja czeka na decyzję (nie jest liczone)',
    'Emergency approved (not counted)': 'Nagła sytuacja zatwierdzona (nie jest liczona)', 'Late cancellation, emergency not accepted': 'Późne anulowanie, nagła sytuacja nie została uznana',
    'Dispute': 'Zgłoś sprzeciw', 'Dispute sent': 'Sprzeciw wysłany', 'Dispute this record?': 'Zgłosić sprzeciw wobec tego wpisu?', 'Say what is wrong. The agency will see it.': 'Napisz, co jest nie tak. Agencja to zobaczy.',
    'Sent to the agency.': 'Wysłano do agencji.', 'Emergency waiting for a decision': 'Nagła sytuacja czeka na decyzję', 'It isn\'t counted while the agency decides.': 'Nie jest liczona, dopóki agencja decyduje.',
    'Emergency approved': 'Nagła sytuacja zatwierdzona', 'This doesn\'t count against you.': 'Nie wpływa to negatywnie na Ciebie.', 'Emergency not accepted': 'Nagła sytuacja nie została uznana',
    'It counts as a late cancellation.': 'Liczy się jako późne anulowanie.',
    'You cancelled with less than a day of notice. This counts towards your Reliability Score.': 'Anulowano z wyprzedzeniem krótszym niż jeden dzień. Wpływa to na Twój wskaźnik rzetelności.',
    'No shifts match': 'Brak pasujących zmian', 'Try clearing your filters to see every shift.': 'Wyczyść filtry, aby zobaczyć wszystkie zmiany.', 'Clear filters': 'Wyczyść filtry',
    'No shifts right now': 'Na razie brak zmian', 'New shifts show up here as soon as agencies post them.': 'Nowe zmiany pojawią się tutaj, gdy tylko agencje je dodadzą.',
    'No shifts booked yet': 'Brak zarezerwowanych zmian', 'When you join a shift it will show up here.': 'Gdy zarezerwujesz zmianę, pojawi się tutaj.', 'Find shifts': 'Znajdź zmiany',
    // messages
    'Your agencies': 'Twoje agencje', 'Unread': 'Nieprzeczytane', 'Say hello': 'Przywitaj się', 'No messages yet': 'Brak wiadomości',
    'Join a shift and the agency appears here, so you can message them.': 'Zarezerwuj zmianę, a agencja pojawi się tutaj i będzie można do niej napisać.',
    'Nothing unread.': 'Brak nieprzeczytanych.', 'No matches.': 'Brak wyników.', 'Messaging isn\'t switched on yet.': 'Wiadomości nie są jeszcze włączone.', 'Show messages': 'Pokaż wiadomości',
    'Sending…': 'Wysyłanie…', 'No messages yet. Say hello.': 'Brak wiadomości. Przywitaj się.', 'Write a message': 'Napisz wiadomość', 'Back to messages': 'Wróć do wiadomości',
    'Voice call': 'Połączenie głosowe', 'Video call': 'Połączenie wideo', 'Attach a photo or PDF': 'Dołącz zdjęcie lub PDF', 'Send a file': 'Wyślij plik', 'Take a photo': 'Zrób zdjęcie',
    'Choose from my photos': 'Wybierz ze zdjęć', 'Photo or PDF': 'Zdjęcie lub PDF', 'Photo': 'Zdjęcie', 'PDF': 'PDF', 'Camera': 'Kamera', 'Seen': 'Wyświetlono', 'Sent': 'Wysłano',
    'Text, photos and PDFs. Don\'t send ID, passports or bank details. For anything urgent on site, call.': 'Tekst, zdjęcia i pliki PDF. Nie wysyłaj dokumentów tożsamości, paszportów ani danych bankowych. W pilnych sprawach na budowie zadzwoń.',
    'Only share what the job needs: site photos, RAMS, directions, timesheets. Never send passports, ID, share codes or bank details. Everyone in this chat can see files.': 'Udostępniaj tylko to, czego wymaga praca: zdjęcia z budowy, RAMS, dojazd, karty czasu pracy. Nigdy nie wysyłaj paszportów, dokumentów tożsamości, kodów udostępniania ani danych bankowych. Pliki widzą wszyscy w tym czacie.',
    'Check it isn\'t ID, a passport, a share code or bank details. Everyone in this chat can see it.': 'Sprawdź, czy to nie jest dokument tożsamości, paszport, kod udostępniania ani dane bankowe. Widzą to wszyscy w tym czacie.',
    'Send this?': 'Wysłać to?', 'Send this photo?': 'Wysłać to zdjęcie?', 'Send this PDF?': 'Wysłać ten PDF?', 'Preview': 'Podgląd', 'Add a message (optional)': 'Dodaj wiadomość (opcjonalnie)',
    'This shift is no longer booked, so you can\'t reply here.': 'Ta zmiana nie jest już zarezerwowana, więc nie możesz tu odpowiedzieć.',
    'Mute': 'Wycisz', 'Camera off': 'Wyłącz kamerę', 'End': 'Zakończ', 'Answer': 'Odbierz', 'Calling…': 'Dzwonienie…', 'Connecting…': 'Łączenie…', 'Reconnecting…': 'Ponowne łączenie…',
    'The call dropped.': 'Połączenie zostało przerwane.', 'No answer.': 'Brak odpowiedzi.', 'Call declined.': 'Połączenie odrzucone.', 'The call ended.': 'Połączenie zakończone.', 'Call ended.': 'Połączenie zakończone.',
    'Incoming voice call': 'Przychodzące połączenie głosowe', 'Incoming video call': 'Przychodzące połączenie wideo', 'Missed voice call': 'Nieodebrane połączenie głosowe', 'Missed video call': 'Nieodebrane połączenie wideo',
    'Couldn\'t connect the call. This can happen on some mobile networks.': 'Nie udało się nawiązać połączenia. Może się to zdarzyć w niektórych sieciach komórkowych.',
    'Couldn\'t open that conversation.': 'Nie udało się otworzyć tej rozmowy.', 'Conversation not found.': 'Nie znaleziono rozmowy.', 'That conversation is no longer available.': 'Ta rozmowa nie jest już dostępna.',
    'Couldn\'t load this photo.': 'Nie udało się wczytać tego zdjęcia.', 'Couldn\'t upload that. Check your signal and try again.': 'Nie udało się wysłać. Sprawdź zasięg i spróbuj ponownie.',
    'That photo is too big.': 'To zdjęcie jest za duże.', 'That PDF is over 10 MB.': 'Ten plik PDF ma ponad 10 MB.', 'That doesn\'t look like a PDF.': 'To nie wygląda na plik PDF.',
    'Couldn\'t read that photo.': 'Nie udało się odczytać tego zdjęcia.', 'That photo type isn\'t supported. Try a JPEG or PNG.': 'Ten typ zdjęcia nie jest obsługiwany. Spróbuj JPEG lub PNG.',
    'Back online': 'Znowu online', 'Voice': 'Głosowe', 'Video': 'Wideo', 'Your file': 'Twój plik',
    // profile
    'Add profile picture': 'Dodaj zdjęcie profilowe', 'Change profile picture': 'Zmień zdjęcie profilowe', 'Profile picture': 'Zdjęcie profilowe', 'Save picture': 'Zapisz zdjęcie', 'Remove picture': 'Usuń zdjęcie',
    'Picture saved.': 'Zdjęcie zapisane.', 'That picture couldn\'t be opened. Try a different one.': 'Nie udało się otworzyć tego zdjęcia. Spróbuj innego.',
    'Couldn\'t save your picture. Check your signal and try again.': 'Nie udało się zapisać zdjęcia. Sprawdź zasięg i spróbuj ponownie.',
    'My age': 'Mój wiek', 'Agencies see this': 'Widzą to agencje', 'Where I live': 'Gdzie mieszkam', 'Postcode area': 'Obszar kodu pocztowego', 'I will travel': 'Dojadę', 'From home': 'Od domu',
    'My jobs': 'Moja praca', 'Lowest pay': 'Najniższa stawka', 'Per hour': 'Za godzinę', 'TAP TO OPEN': 'DOTKNIJ, ABY OTWORZYĆ', 'My details': 'Moje dane', 'Postcode, travel, jobs, pay': 'Kod pocztowy, dojazd, praca, stawka',
    'My cards': 'Moje karty', 'None added yet': 'Jeszcze nic nie dodano', 'Right to work': 'Prawo do pracy', 'Not added yet': 'Jeszcze nie dodano', 'Needs a new photo': 'Potrzebne nowe zdjęcie',
    'Checked by an agency': 'Sprawdzone przez agencję', 'Photo added. Waiting for an agency': 'Zdjęcie dodane. Czeka na agencję', 'Photo added ✓': 'Zdjęcie dodane ✓', 'Photo added': 'Zdjęcie dodane',
    'Add a photo to book shifts': 'Dodaj zdjęcie, aby rezerwować zmiany', 'Days I can\'t work': 'Dni, w których nie mogę pracować', 'None added': 'Brak dodanych', 'Date of birth': 'Data urodzenia',
    'Add it to book shifts': 'Dodaj, aby rezerwować zmiany', 'Let\'s get you ready for work': 'Przygotujmy Cię do pracy',
    'Finish these 3 steps, then you can start booking shifts.': 'Wykonaj te 3 kroki, a potem możesz zacząć rezerwować zmiany.', 'Nice, 1 done': 'Świetnie, 1 gotowe',
    'Two more steps. It takes about 3 minutes.': 'Jeszcze dwa kroki. To około 3 minut.', 'Last step': 'Ostatni krok', 'Add your CSCS card. You can add more tickets later.': 'Dodaj kartę CSCS. Kolejne uprawnienia możesz dodać później.',
    'You\'re ready': 'Wszystko gotowe', 'Everything is set. Time to find your first shift.': 'Wszystko ustawione. Czas znaleźć pierwszą zmianę.',
    'Where you live, your work, your pay': 'Gdzie mieszkasz, jaką pracę wykonujesz, jaka stawka', 'Add a photo of your proof': 'Dodaj zdjęcie dokumentu', 'Your proof, so agencies can check it': 'Twój dokument, aby agencje mogły go sprawdzić',
    'CSCS card and tickets': 'Karta CSCS i uprawnienia', 'Card added': 'Karta dodana', 'Skipped for now': 'Na razie pominięto', 'I don\'t have a CSCS card yet': 'Nie mam jeszcze karty CSCS',
    'Start booking shifts': 'Zacznij rezerwować zmiany', '🔒 Start booking shifts': '🔒 Zacznij rezerwować zmiany', 'You can change any of this later in Profile.': 'Wszystko możesz później zmienić w Profilu.',
    'Finish all 3 steps to unlock.': 'Wykonaj wszystkie 3 kroki, aby odblokować.', 'Next: add my details': 'Dalej: dodaj moje dane', 'Next: add my right to work': 'Dalej: dodaj prawo do pracy',
    '1. My details': '1. Moje dane', '2. Right to work': '2. Prawo do pracy', '3. My cards': '3. Moje karty', 'Needed before your first day': 'Potrzebne przed pierwszym dniem', 'CSCS card, tickets': 'Karta CSCS, uprawnienia',
    'Pick at least one job role.': 'Wybierz co najmniej jedno stanowisko.', 'Saved.': 'Zapisano.', 'Couldn\'t save your details. Please try again.': 'Nie udało się zapisać danych. Spróbuj ponownie.',
    'Where do you live?': 'Gdzie mieszkasz?', 'First half of your postcode, for example RM10': 'Pierwsza część kodu pocztowego, na przykład RM10', 'How far will you travel?': 'Jak daleko dojedziesz?', 'In miles': 'W milach',
    'What work do you do?': 'Jaką pracę wykonujesz?', 'Tick at least one': 'Zaznacz co najmniej jedno', 'Lowest pay you will take': 'Najniższa stawka, jaką zaakceptujesz', '£ per hour. You can leave this empty.': '£ za godzinę. Możesz zostawić puste.',
    'You must be 18 or over. Agencies you book with see your age, not your birthday.': 'Musisz mieć 18 lat lub więcej. Agencje, u których rezerwujesz, widzą Twój wiek, a nie datę urodzenia.',
    'Tap the days you can\'t work. Agencies only see these if they clash with their shift.': 'Dotknij dni, w których nie możesz pracować. Agencje widzą je tylko wtedy, gdy kolidują z ich zmianą.',
    'Red days: you can\'t work. Tap a red day again to remove it.': 'Czerwone dni: nie możesz pracować. Dotknij czerwonego dnia ponownie, aby go usunąć.',
    // right to work and cards
    'Right to work checked ✓': 'Prawo do pracy sprawdzone ✓', 'Right to work: check needed': 'Prawo do pracy: wymaga sprawdzenia', 'Right to work: check again soon': 'Prawo do pracy: wkrótce sprawdź ponownie',
    'Right to work: check again now': 'Prawo do pracy: sprawdź ponownie teraz', 'An agency has checked your right to work ✓': 'Agencja sprawdziła Twoje prawo do pracy ✓',
    'Waiting for an agency. They check it before your first day. You don\'t need to do anything.': 'Czeka na agencję. Sprawdzi to przed Twoim pierwszym dniem. Nie musisz nic robić.',
    'A photo is needed before you can book a shift. You only do this once.': 'Przed rezerwacją zmiany potrzebne jest zdjęcie. Robisz to tylko raz.',
    'What can you show?': 'Co możesz pokazać?', 'Tap what you can show first.': 'Najpierw dotknij tego, co możesz pokazać.', 'British or Irish passport': 'Brytyjski lub irlandzki paszport', 'Passport': 'Paszport',
    'Home Office share code': 'Kod udostępniania Home Office', 'Share code': 'Kod udostępniania', 'Other documents': 'Inne dokumenty', 'Other': 'Inne', 'Another document': 'Inny dokument', 'Document': 'Dokument',
    'Show my date of birth': 'Pokaż moją datę urodzenia', 'Only to agencies you book with, so they can check your share code. Off unless you turn it on.': 'Tylko agencjom, u których rezerwujesz, aby mogły sprawdzić Twój kod udostępniania. Wyłączone, dopóki tego nie włączysz.',
    'Share code: take a photo or screenshot of the code. The agency checks it on the Home Office website.': 'Kod udostępniania: zrób zdjęcie lub zrzut ekranu kodu. Agencja sprawdzi go na stronie Home Office.',
    'The photo you chose': 'Wybrane zdjęcie', 'Save my photo': 'Zapisz moje zdjęcie', 'Choose another photo': 'Wybierz inne zdjęcie', 'I have the right to work in the UK': 'Mam prawo do pracy w Wielkiej Brytanii',
    'Your right to work photo': 'Twoje zdjęcie dokumentu o prawie do pracy', 'Show my photo': 'Pokaż moje zdjęcie', 'Take a new photo': 'Zrób nowe zdjęcie', 'Delete my photo': 'Usuń moje zdjęcie',
    'Who has looked': 'Kto oglądał', 'No agency has opened it yet.': 'Żadna agencja jeszcze tego nie otworzyła.', 'You said you have the right to work ✓': 'Zadeklarowano prawo do pracy ✓',
    'Saved. You can now join shifts.': 'Zapisano. Możesz teraz rezerwować zmiany.', 'Saved. Agencies you are booked with can now see it.': 'Zapisano. Agencje, u których masz rezerwację, mogą to teraz zobaczyć.',
    'Please use a photo.': 'Użyj zdjęcia.', 'Couldn\'t read that photo. Please try a normal photo.': 'Nie udało się odczytać zdjęcia. Spróbuj zwykłego zdjęcia.',
    'That photo is too big. The limit is 5MB.': 'To zdjęcie jest za duże. Limit to 5 MB.', 'Upload didn\'t work. Please try again.': 'Wysyłanie nie powiodło się. Spróbuj ponownie.',
    'Couldn\'t save your photo. Please try again.': 'Nie udało się zapisać zdjęcia. Spróbuj ponownie.', 'Couldn\'t open your photo.': 'Nie udało się otworzyć zdjęcia.',
    'Delete your photo?': 'Usunąć Twoje zdjęcie?', 'Couldn\'t delete it. Please try again.': 'Nie udało się usunąć. Spróbuj ponownie.', 'Deleted.': 'Usunięto.',
    'Couldn\'t change that. Please try again.': 'Nie udało się tego zmienić. Spróbuj ponownie.', 'Couldn\'t save that. Please try again.': 'Nie udało się tego zapisać. Spróbuj ponownie.',
    'This part isn\'t switched on yet.': 'Ta część nie jest jeszcze włączona.',
    'Add a card': 'Dodaj kartę', 'Which one?': 'Którą?', 'Expiry date on the card. If it only shows a month and year, leave Day empty.': 'Data ważności na karcie. Jeśli widać tylko miesiąc i rok, zostaw pole „Dzień” puste.',
    'Upload for checking': 'Wyślij do sprawdzenia', 'Not accepted': 'Nie zaakceptowano', 'Waiting': 'Oczekuje', 'Pending': 'Oczekuje', 'Expired': 'Wygasła', 'Checked': 'Sprawdzona', 'Verified ✓': 'Zweryfikowana ✓',
    'Expiring soon': 'Wkrótce wygasa', 'Which colour?': 'Który kolor?', 'Which ticket?': 'Które uprawnienie?', 'CSCS card': 'Karta CSCS', 'Banksman / Marshal ticket': 'Uprawnienie Banksman / Marshal', 'Other ticket': 'Inne uprawnienie',
    'No cards yet. Tap the one you have below.': 'Brak kart. Dotknij poniżej tej, którą masz.', 'Open the PDF': 'Otwórz PDF', 'Uploaded card': 'Przesłana karta', 'Uploads aren\'t switched on yet.': 'Przesyłanie plików nie jest jeszcze włączone.',
    'That card has expired.': 'Ta karta wygasła.', 'Couldn\'t open that file.': 'Nie udało się otworzyć pliku.', 'Couldn\'t read that file. Use a normal photo (JPG or PNG) or a PDF.': 'Nie udało się odczytać pliku. Użyj zwykłego zdjęcia (JPG lub PNG) albo PDF.',
    'That file is too big. The limit is 5MB.': 'Ten plik jest za duży. Limit to 5 MB.', 'Uploaded. It will show as Waiting until it has been checked.': 'Wysłano. Będzie widoczne jako „Oczekuje”, dopóki nie zostanie sprawdzone.',
    'Check the expiry date. Pick a month and year, and a day that exists.': 'Sprawdź datę ważności. Wybierz miesiąc i rok oraz istniejący dzień.',
    // notifications and alerts
    'Don\'t miss a shift': 'Nie przegap zmiany', 'Turn on notifications to hear about new shifts, bookings and messages, even when the app is closed.': 'Włącz powiadomienia, aby dowiadywać się o nowych zmianach, rezerwacjach i wiadomościach, nawet gdy aplikacja jest zamknięta.',
    'Turn on notifications': 'Włącz powiadomienia', 'Get a buzz about new shifts, bookings and card checks, even when the app is closed.': 'Otrzymuj powiadomienia o nowych zmianach, rezerwacjach i sprawdzeniu kart, nawet gdy aplikacja jest zamknięta.',
    'Turn on alerts': 'Włącz alerty', 'Turn off alerts': 'Wyłącz alerty', 'Alerts aren\'t switched on yet.': 'Alerty nie są jeszcze włączone.', 'Alerts are on for this device.': 'Alerty są włączone na tym urządzeniu.',
    'Alerts are off for this device.': 'Alerty są wyłączone na tym urządzeniu.', 'Alerts are blocked. Allow them in your phone\'s settings for SiteUnion.': 'Alerty są zablokowane. Zezwól na nie w ustawieniach telefonu dla SiteUnion.',
    'Alerts were not allowed.': 'Nie zezwolono na alerty.', 'On iPhone, add SiteUnion to your Home Screen first. Open it from there and come back to this page.': 'Na iPhonie najpierw dodaj SiteUnion do ekranu głównego. Otwórz aplikację stamtąd i wróć na tę stronę.',
    'This browser can\'t show alerts.': 'Ta przeglądarka nie może wyświetlać alertów.', 'Couldn\'t change alerts. Please try again.': 'Nie udało się zmienić alertów. Spróbuj ponownie.',
    'Add your right to work photo to book shifts': 'Dodaj zdjęcie dokumentu o prawie do pracy, aby rezerwować zmiany', 'Confirm your right to work to join shifts': 'Potwierdź prawo do pracy, aby rezerwować zmiany',
    'Add your cards →': 'Dodaj swoje karty →', 'Delete my account': 'Usuń moje konto', 'Privacy': 'Prywatność', 'Terms': 'Warunki', 'Delete your account?': 'Usunąć Twoje konto?',
    'Type DELETE to confirm': 'Wpisz DELETE, aby potwierdzić', 'Not deleted. Type DELETE to confirm.': 'Nie usunięto. Wpisz DELETE, aby potwierdzić.', 'Your account has been deleted.': 'Twoje konto zostało usunięte.',
    'Couldn\'t check your account. Please try again.': 'Nie udało się sprawdzić Twojego konta. Spróbuj ponownie.', 'For safety, log out, log in again, then change your password.': 'Ze względów bezpieczeństwa wyloguj się, zaloguj ponownie, a potem zmień hasło.',
    'Password changed.': 'Hasło zmienione.', 'This is a test version. Please don\'t enter real documents or sensitive information.': 'To wersja testowa. Nie wpisuj prawdziwych dokumentów ani danych wrażliwych.',
    'Couldn\'t load shifts.': 'Nie udało się wczytać zmian.',
    // offers
    'Job offer': 'Oferta pracy', 'Accepted': 'Zaakceptowano', 'Declined': 'Odrzucono', 'Offer details': 'Szczegóły oferty', 'Accept offer': 'Przyjmij ofertę', 'Decline this offer?': 'Odrzucić tę ofertę?',
    'You accepted this. It is in My Shifts below.': 'Przyjęto tę ofertę. Znajdziesz ją poniżej w Moich zmianach.', 'You declined this offer.': 'Odrzucono tę ofertę.', 'This offer has expired.': 'Ta oferta wygasła.',
    'Accepting reserves the place straight away. It is only offered to you.': 'Przyjęcie od razu rezerwuje miejsce. Oferta jest tylko dla Ciebie.', 'Offer accepted. The shift is in My Shifts.': 'Oferta przyjęta. Zmiana jest w Moich zmianach.',
    'Offer declined.': 'Oferta odrzucona.',
    // agency page
    'Agency': 'Agencja', 'Approved by SiteUnion': 'Zatwierdzona przez SiteUnion', 'Approved to post shifts on SiteUnion.': 'Zatwierdzona do publikowania zmian w SiteUnion.',
    'Shifts you booked': 'Zarezerwowane przez Ciebie zmiany', 'Shifts you finished': 'Ukończone przez Ciebie zmiany', 'Open shifts now': 'Aktualnie dostępne zmiany', 'Their open shifts': 'Ich dostępne zmiany',
    // dates and common words used as whole labels
    'Monday to Friday': 'Od poniedziałku do piątku', 'Monday to Saturday': 'Od poniedziałku do soboty', 'Monday to Sunday': 'Od poniedziałku do niedzieli', 'Weekend': 'Weekend', 'Saturday only': 'Tylko sobota', 'Sunday only': 'Tylko niedziela',
    'Saturday': 'sobota', 'Sunday': 'niedziela', 'Temporary': 'Tymczasowa', 'Permanent': 'Stała',
    'January': 'styczeń', 'February': 'luty', 'March': 'marzec', 'April': 'kwiecień', 'May': 'maj', 'June': 'czerwiec', 'July': 'lipiec', 'August': 'sierpień', 'September': 'wrzesień', 'October': 'październik', 'November': 'listopad', 'December': 'grudzień',
    'Jan': 'sty', 'Feb': 'lut', 'Mar': 'mar', 'Apr': 'kwi', 'Jun': 'cze', 'Jul': 'lip', 'Aug': 'sie', 'Sep': 'wrz', 'Oct': 'paź', 'Nov': 'lis', 'Dec': 'gru'
  };

  var tpl = [
    // aria-labels and cards
    ['Quick book {} in {}', 'Rezerwuj: {1}, {2}'], ['See details {} in {}', 'Szczegóły: {1}, {2}'], ['Booked {} in {}', 'Zarezerwowano: {1}, {2}'],
    ['{} in {}. Open the shift.', '{1}, {2}. Otwórz zmianę.'], ['Cancel booking for {} in {}', 'Anuluj rezerwację: {1}, {2}'],
    ['Remove cancelled shift, {} in {}', 'Usuń odwołaną zmianę: {1}, {2}'], ['View messages with {}', 'Zobacz wiadomości z: {1}'],
    ['Message ({n})', 'Napisz ({1})'], ['Message {A}', 'Napisz do: {1}'], ['See {A}', 'Zobacz: {1}'], ['{}, {n} unread', '{1}, nieprzeczytane: {2}'],
    ['Welcome, {}', 'Witaj, {1}'], ['STEP {n} OF 3', 'KROK {1} Z 3'], ['Notifications, {n} new', 'Powiadomienia, nowe: {1}'],
    // my shifts
    ['{A} deleted this shift. It doesn\'t affect your score.', 'Agencja {1} usunęła tę zmianę. Nie wpływa to na Twój wskaźnik.'],
    ['{A} hasn\'t marked attendance yet.', 'Agencja {1} nie oznaczyła jeszcze obecności.'],
    ['{A} has checked your right to work.', 'Agencja {1} sprawdziła Twoje prawo do pracy.'],
    ['Before your first day, {A} must check your right to work and ID. They can see your email.', 'Przed pierwszym dniem agencja {1} musi sprawdzić Twoje prawo do pracy i dokument tożsamości. Widzi Twój adres e-mail.'],
    ['{A} recorded you as absent on {}. This counts towards your Reliability Score.', 'Agencja {1} odnotowała Twoją nieobecność w dniu {2}. Wpływa to na Twój wskaźnik rzetelności.'],
    ['Waiting for {A} to review it. The record still counts until they change it.\nYou wrote: {}', 'Czekamy, aż agencja {1} to sprawdzi. Wpis nadal się liczy, dopóki go nie zmieni.\nNapisano: {2}'],
    ['{A} will be told. Declining doesn\'t affect your score.', 'Agencja {1} zostanie powiadomiona. Odrzucenie nie wpływa na Twój wskaźnik.'],
    // notifications
    ['{A} sent you a message', 'Nowa wiadomość od: {1}'], ['{A} sent you {n} messages', 'Nowe wiadomości od: {1} ({2})'], ['Missed call from {A}', 'Nieodebrane połączenie od: {1}'],
    ['{n} missed calls from {A}', 'Nieodebrane połączenia od {2}: {1}'], ['{n} job offer waiting for your answer', 'Oferty pracy czekające na Twoją odpowiedź: {1}'],
    ['{n} job offers waiting for your answer', 'Oferty pracy czekające na Twoją odpowiedź: {1}'],
    ['{n} more shift need cards you haven\'t had verified: {}.', 'Kolejne zmiany ({1}) wymagają kart, które nie zostały jeszcze sprawdzone: {2}.'],
    ['{n} more shifts need cards you haven\'t had verified: {}.', 'Kolejne zmiany ({1}) wymagają kart, które nie zostały jeszcze sprawdzone: {2}.'],
    // shift detail
    ['{n} of {n} places', '{1} z {2} miejsc'],
    // offers
    ['Client: {}', 'Klient: {1}'], ['Ends: {}', 'Koniec: {1}'], ['Work: {}', 'Praca: {1}'], ['Safety: {}', 'Bezpieczeństwo: {1}'], ['Expenses: {}', 'Koszty: {1}'],
    ['To accept, you need a verified card first: {}. Add it in your Profile.', 'Aby przyjąć, najpierw potrzebujesz zweryfikowanej karty: {1}. Dodaj ją w Profilu.'],
    ['You and {A}', 'Ty i {1}'], ['{A}, added {}', '{1}, dodano {2}'], ['Expires {}', 'Wygasa {1}'], ['Added by {}', 'Dodane przez: {1}']
  ];

  var fn = [
    [/^£(\d+(?:\.\d+)?)\/hr$/, function (m) { return money(m[1]) + '/godz.'; }],
    [/^£(\d+(?:\.\d+)?) an hour · paid (\w+)$/, function (m) { return money(m[1]) + ' za godzinę · płatne ' + (PAID[m[2].toLowerCase()] || m[2]); }],
    [/^(\d+) spots? left$/, function (m) { var n = Number(m[1]); return many(n, 'Zostało 1 wolne miejsce', 'Zostały ' + n + ' wolne miejsca', 'Zostało ' + n + ' wolnych miejsc'); }],
    [/^(\d+) miles?$/, function (m) { return m[1] + ' ' + many(m[1], 'mila', 'mile', 'mil'); }],
    [/^(\d+) days? added$/, function (m) { return 'Dodane dni: ' + m[1]; }],
    [/^(\d+) checked(?:, (\d+) waiting)?$/, function (m) { return 'Sprawdzone: ' + m[1] + (m[2] ? ', oczekuje: ' + m[2] : ''); }],
    [/^(\d+) waiting to be checked$/, function (m) { return 'Oczekuje na sprawdzenie: ' + m[1]; }],
    [/^(\d+) done · (\d+) missed$/, function (m) { return 'Ukończone: ' + m[1] + ' · Opuszczone: ' + m[2]; }],
    [/^(\d+) completed shifts?, (\d+) no-shows?, (\d+) late cancellations?$/, function (m) { return 'Ukończone zmiany: ' + m[1] + ', niestawienia się: ' + m[2] + ', późne anulowania: ' + m[3]; }],
    [/^£(\d+)\.(\d+)$/, function (m) { return '£' + m[1] + ',' + m[2]; }],
    [/^(.+) · (Temporary|Permanent)$/, function (m) { return m[1] + ' · ' + (m[2] === 'Temporary' ? 'Tymczasowa' : 'Stała'); }],
    [/^· Version (\d+)$/, function (m) { return '· Wersja ' + m[1]; }],
    [/^Age (\d+)$/, function (m) { return 'Wiek: ' + m[1]; }],
    [/^[\s\S]+$/, wholeDate],
    [/^[\s\S]+$/, function (m) {
      var mm = m[0].match(/^([\s\S]*?)(, | · )([^,·]+)$/); if (!mm) return null;
      var t = sub(mm[3]); return t === null || t === mm[3] ? null : mm[1] + mm[2] + t;
    }]
  ];
  // Version 81: shift changed by the agency
  (function (more) { for (var k in more) if (!(k in exact)) exact[k] = more[k]; })({"This shift was changed": "Ta zmiana została zmieniona", "OK, got it": "OK, rozumiem", "Cancel, no score change": "Anuluj bez utraty punktów", "Date": "Data", "Times": "Godziny", "Location": "Miejsce", "Pay": "Stawka", "Paid": "Wypłata", "Role": "Rola", "Client": "Klient", "Job type": "Rodzaj pracy", "Cards needed": "Wymagane karty", "What the work involves": "Na czym polega praca", "Safety risks": "Zagrożenia", "Expenses": "Koszty", "Updated": "Zaktualizowano", "The agency changed this shift, so cancelling won't affect your score. The agency will see your reason.": "Agencja zmieniła tę zmianę, więc anulowanie nie wpłynie na Twój wskaźnik. Agencja zobaczy Twój powód.", "A booked shift was changed": "Zarezerwowana zmiana została zmieniona"});
  tpl.push(['{n} booked shifts were changed', "Zmienione zarezerwowane zmiany: {1}"]);
  // Version 83: share my profile
  (function (more) { for (var k in more) if (!(k in exact)) exact[k] = more[k]; })({"Share my profile": "Udostępnij mój profil", "Show agencies your cards, score and work history.": "Pokaż agencjom swoje karty, wynik i historię pracy.", "Send this to any agency, even one not on SiteUnion.": "Wyślij to do dowolnej agencji, nawet takiej, której nie ma w SiteUnion.", "Copy link": "Kopiuj link", "Share": "Udostępnij", "Agencies see your first name, jobs, cards, score and work history.": "Agencje zobaczą Twoje imię, zawody, karty, wynik i historię pracy.", "They never see your postcode, email, age or documents.": "Nigdy nie zobaczą Twojego kodu pocztowego, e-maila, wieku ani dokumentów.", "Turn off my link": "Wyłącz mój link", "Link copied.": "Link skopiowany.", "Couldn't copy. Press and hold the link to copy it.": "Nie udało się skopiować. Przytrzymaj link, aby go skopiować.", "Your link is off. Old links won't work any more.": "Twój link jest wyłączony. Stare linki nie będą już działać.", "We couldn't turn off your link. Try again.": "Nie udało się wyłączyć linku. Spróbuj ponownie.", "We couldn't make your link. Try again.": "Nie udało się utworzyć linku. Spróbuj ponownie.", "Finish setting up your profile first.": "Najpierw dokończ konfigurację profilu."});
  // Version 85: minimum Reliability Score
  (function (more) { for (var k in more) if (!(k in exact)) exact[k] = more[k]; })({"Can't book yet": "Nie możesz jeszcze zarezerwować", "SCORE NEEDED": "WYMAGANY WSKAŹNIK"});
  tpl.push(["Needs a Reliability Score of {n}+", "Wymagany wskaźnik niezawodności: {1}+"], ["Yours is {n}. Finish shifts to raise it (+5 each).", "Twój to {1}. Kończ zmiany, aby go podnieść (+5 za każdą)."], ["{n}+ score shift. You qualify", "Zmiana dla wskaźnika {1}+. Spełniasz warunek"], ["{n} or higher. Yours is {n}", "{1} lub więcej. Twój to {2}"], ["This shift needs a Reliability Score of {n} or higher. Yours is {n}.", "Ta zmiana wymaga wskaźnika niezawodności {1} lub wyższego. Twój to {2}."], ["Can't book yet {} in {}", "Nie możesz jeszcze zarezerwować: {1}, {2}"]);
  // Version 89: shifts at your lowest pay first
  (function (more) { for (var k in more) if (!(k in exact)) exact[k] = more[k]; })({"Other shifts": "Inne zmiany"});
  tpl.push(["£{}/hr or more", "£{1}/godz. lub więcej"]);
  // Version 91: new workers and distance
  (function (more) { for (var k in more) if (!(k in exact)) exact[k] = more[k]; })({"New": "Nowy", "You show as New until you finish 3 shifts.": "Widnieje „Nowy”, dopóki nie ukończysz 3 zmian.", "1 mile": "1 mila"});
  tpl.push(["{n} of 3 shifts done", "{1} z 3 zmian ukończone"], ["{n} of 3 shifts", "{1} z 3 zmian"], ["Within {n} miles", "W promieniu {1} mil"], ["£{}/hr or more, within {n} miles", "£{1}/godz. lub więcej, w promieniu {2} mil"], ["New worker · {n} of 3 shifts done", "Nowy pracownik · {1} z 3 zmian ukończone"]);
  // Version 92: filters
  (function (more) { for (var k in more) if (!(k in exact)) exact[k] = more[k]; })({"How far from home": "Jak daleko od domu", "Any distance": "Dowolna odległość"});
  // Version 93: a location needs a postcode area
  exact["Please add the postcode area to the location, like Barking IG11."] = "Dodaj kod obszaru do lokalizacji, np. Barking IG11.";
  // Version 96: shifts that need a card, and new workers on minimum-score shifts
  (function (more) { for (var k in more) if (!(k in exact)) exact[k] = more[k]; })({"Needs your card": "Wymaga Twojej karty", "Add it in your Profile. Once it's checked, you can book this shift.": "Dodaj ją w Profilu. Gdy zostanie sprawdzona, możesz zarezerwować tę zmianę."});
  tpl.push(["Needs your {}", "Wymaga Twojej karty: {1}"], ["New workers can book this after 3 finished shifts. You've done {n}.", "Nowi pracownicy mogą zarezerwować tę zmianę po 3 ukończonych zmianach. Masz ukończone: {1}."], ["This shift needs your {}. Add it in your Profile. Once it's checked, you can book.", "Ta zmiana wymaga Twojej karty: {1}. Dodaj ją w Profilu. Gdy zostanie sprawdzona, możesz rezerwować."], ["This shift needs a Reliability Score of {n} or higher. New workers can book it after 3 finished shifts.", "Ta zmiana wymaga wskaźnika niezawodności {1} lub wyższego. Nowi pracownicy mogą ją zarezerwować po 3 ukończonych zmianach."], ["{n} or higher. You show as New ({n} of 3 shifts)", "{1} lub więcej. Widniejesz jako Nowy ({2} z 3 zmian)"]);
  window.suAppDict('pl', { exact: exact, tpl: tpl, fn: fn, sub: sub });
})();
