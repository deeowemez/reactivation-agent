// Send run: follow-ups are fixed text (no model), at most 2 (a database constraint enforces it too).
const facts = $('load facts').first().json.doc;
const d = $json.d;
const subject = SUBJECT_NAMES(facts)[d.subject] || d.subject;
const FOOTER = "\n\nIf you'd rather not hear from us again, just reply and say so.";
const text = d.followup_no === 1
  ? 'Hi ' + d.first_name + ',\n\nJust following up on my last note: would a free ' + subject + ' trial lesson still be useful? ' +
    'If you let me know, I\'ll suggest some times.\n\nMeridian Tutors'
  : 'Hi ' + d.first_name + ',\n\nThis is my last note about the free ' + subject + ' trial. If now isn\'t the right time, ' +
    'that\'s fine: just reply whenever it suits you.\n\nMeridian Tutors';
return { json: { d, kind: 'followup', followup_no: d.followup_no, body: text + FOOTER, blocked: [], calls: [],
  subject: 'Re: A quick check-in from Meridian Tutors' } };
