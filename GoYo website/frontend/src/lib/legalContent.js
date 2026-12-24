// Structured legal content for the marketing site. Kept in sync (wording-wise)
// with the in-app documents in flutter_app/lib/legal_pages.dart.
//
// A document is { title, subtitle, blocks }. Each block is one of:
//   { type: 'section', text }   → numbered top-level heading
//   { type: 'sub',     text }   → bold sub-heading
//   { type: 'p',       text }   → paragraph
//   { type: 'bullets', items }  → bulleted list
//   { type: 'link', text, href } → a link on its own line

export const EFFECTIVE_DATE = 'July 28, 2026'
// Bumped whenever the text materially changes — Section 14 promises
// this date moves, so it is part of the policy, not decoration.
export const LAST_UPDATED = 'December 24, 2026'
export const CONTACT_EMAIL = 'support@goyonders.com'
export const PRIVACY_EMAIL = 'privacy@goyonders.com'

export const privacyPolicy = {
  id: 'privacy',
  title: 'Privacy Policy',
  subtitle:
    'This Privacy Policy explains what information GoYo (“GoYo”, “we”, “us”, or “our”) collects when you use the GoYo mobile application and related services (the “Service”), how and why we collect it, how we use and share it, and the choices and rights you have. Please read it carefully. By creating an account or using the Service, you acknowledge that you have read and understood this Privacy Policy.',
  blocks: [
    { type: 'section', text: '1. Who We Are' },
    { type: 'p', text: 'GoYo is a travel application that lets you explore places on a map, build multi-day road-trip itineraries, check in to and rate places you visit, earn experience points (XP), levels and virtual GoYo Coins, and connect with fellow travellers through our “Connect” feature. GoYo is the data controller responsible for your personal information. If you have any questions, you can reach us at ' + PRIVACY_EMAIL + '.' },

    { type: 'section', text: '2. Information We Collect' },
    { type: 'p', text: 'We collect the categories of personal data set out below. We have tried to be as detailed as possible so there is no misunderstanding about what we hold.' },
    { type: 'sub', text: 'a) Information you provide directly' },
    { type: 'bullets', items: [
      'Account and identity data: your email address, your password (which we store only in a securely hashed form and never in plain text), and your chosen username.',
      'Profile and personal details: your legal first and last name, date of birth, gender, phone number, and postal or mailing address, where you choose to add them.',
      'Profile photo and images: your profile picture, photos you upload when you check in to a place, and the photos you add to your Connect profile.',
      'Connect (traveller matching) data: your display name, age, gender, a short bio, your interests, your “home” location and its label, and any content you exchange — including the messages you send in Connect chats and any reports you file about other users. Connect chats and voice notes are encrypted. Each conversation has its own key, and we hold that key so that signing back in with the same Google account restores your conversations on a new phone. That recovery is only possible because we can reach the key, which means GoYo is technically able to read these messages; we do so only where we must, such as investigating a report or complying with a legal obligation. The keys are stored encrypted with a secret kept outside the database, so a stolen copy of our database does not expose them.',
      'Voice notes: if you record a voice note in a Connect chat, we receive and store that recording. It is encrypted on your device before it is sent. As with your messages, we hold the key, so we are technically able to play it back, and we do so only where we must, such as investigating a report or complying with a legal obligation. We use your microphone only while you are holding the record button down, never in the background and never anywhere else in the app. Voice notes are deleted automatically 30 days after they are sent.',
      'Group chats: if you create or join a group, we store its name and photo, who is in it and who runs it, the invitations sent and how they were answered, and the messages sent in it. Everyone in a group sees your first name and your profile or Connect photo. Group messages are encrypted with a key that belongs to the group, and we hold that key in the same way as for your other chats. The name and photo of a group are not encrypted.',
      'Trips you share: when you share a trip in a chat, we store a copy of it as it was at that moment: its title, dates, places and route. The copy is not encrypted, so that we can show it to the people in that chat. It never includes your budget, your dietary or accessibility needs, who you travel with or your interests, and it includes where you are staying and the time of each stop only if you choose so. You can stop sharing at any time, but a copy that somebody has already saved on their phone stays with them. You can also make a link to a trip and send it outside GoYo. The link and its page show nothing about the trip. A GoYo member who opens it sees your first name and photo and can ask to connect; the trip opens only for people you are connected with. A link works for 30 days or until you stop it. On Android the app sends a picture of the trip card along with the link. It shows the title, place, dates and photo of the trip to anyone who receives it, and they can pass it on.',
      'Content you create: places or spots you add to the map (including their coordinates and descriptions), ratings and reviews, saved places, and itineraries you build.',
      'Photo reports: if you report a spot photo, we store which photo it was, the reason you chose, when you reported it, and any reply we send you.',
      'Communications: the contents of messages you send us when you request help or support, and information you submit in account-deletion requests (including any reason you provide).',
    ] },
    { type: 'sub', text: 'b) Information we collect automatically (back-end / invisible collection)' },
    { type: 'p', text: 'When you use the Service, some information is collected automatically by our servers and app, even if you do not actively type it in:' },
    { type: 'bullets', items: [
      'IP address — collected each time your app or device connects to our servers.',
      'Approximate location derived from your IP address (for example, the city and country), which we record alongside sign-in events for security.',
      'Precise device location (GPS) — collected, with your device-level permission, when you use location features such as checking in to a place (we verify you are within 150 metres of the spot, or 200 metres for wide-area spots such as beaches, waterfalls and caves) or setting your Connect home location. You can turn this off in your device settings, though some features will not work without it.',
      'Device and technical data: your device name and model, app version, operating system, and session/authentication tokens.',
      'Push notification token: if you allow notifications, the app registers a push token with us, which we store linked to your account together with your phone’s platform (Android or iOS) and when it was last used (updated each time you open the app). We use it so we can send notifications to your phone — about new connections, messages, intro messages, notices from the GoYo team, and a place you added not being approved. You can turn notifications off in the app (Profile › Account settings › Notifications › Device notifications) or in your phone’s settings.',
      'Diagnostics: if you leave “Share diagnostics” switched on in Account settings, the app reports crashes (the error and a stack trace), how long it takes to start, and how long requests to our servers take, along with your app version, operating system and device model. These reports are sent only to GoYo — we use no third-party crash or analytics service. They are labelled with a random identifier created on your device, not with your name or email, so several reports about one fault can be recognised as the same problem; turning the setting off deletes that identifier. Addresses in the report are stripped of anything identifying before it leaves your device, and reports never include your location, your messages, your photos or what you searched for. We keep them for 90 days.',
      'Login and activity data: sign-in timestamps, the device used, usage of features, spots you complete, and your XP, levels, GoYo Coins and referral activity.',
      'Connect activity signals: which travellers you like, pass or star, where in the app you did it (the swipe deck, a username search or the nearby list), and how long a profile was on screen before you decided. We use these to apply daily limits and to tell a considered decision from indiscriminate liking, which helps us find spam and harassment.',
      'Local storage: we store some data on your device (for example cached content, offline check-in queues, session tokens and your preferences) so the app works reliably and offline.',
    ] },
    { type: 'sub', text: 'c) Information we receive from third parties' },
    { type: 'bullets', items: [
      'Sign-in providers: if you sign in with Google or Apple, we receive basic profile information from them, such as your name, email address and profile picture, in accordance with the permissions you grant.',
      'Mapping and location services: when we turn map coordinates into readable place names (reverse geocoding) and calculate routes, coordinates are processed by our mapping providers (see “How We Share Your Information”).',
    ] },
    { type: 'sub', text: 'd) Payment and financial information' },
    { type: 'p', text: 'GoYo does not currently sell subscriptions or process payments inside the app, and GoYo Coins are a virtual, in-app reward with no cash value that cannot be purchased or redeemed for money. We therefore do not currently collect bank account numbers, credit or debit card numbers, or other financial account details. If we introduce paid features or a wallet in the future, payments will be handled by trusted third-party payment processors, and your full card or bank details will be provided to and processed by those processors rather than stored by GoYo. We will update this Policy and, where required, ask for your consent before any such processing begins.' },
    { type: 'sub', text: 'e) Sensitive information and safety processing' },
    { type: 'p', text: 'To keep the Connect community safe, when you upload Connect photos we generate and store a technical “fingerprint” (a perceptual hash) of the image and run automated checks — including a check for the presence of a face and a filter for prohibited language in text you submit. We use these signals, together with an internal trust score, to detect duplicate, fake, abusive or inappropriate content. These checks are used only for moderation and safety and are not used to identify you to advertisers.' },
    { type: 'p', text: 'Every photo you upload — spot photos, your profile picture and Connect photos — is checked automatically for sexually explicit content, first on your phone and then again on our own servers. Both checks run only on your phone and on GoYo’s servers: your photos are not sent to any outside moderation service. We store the outcome with the photo. A spot photo the check is unsure about is held, visible only to you, until a member of the GoYo team has reviewed it.' },

    { type: 'section', text: '3. How We Collect Your Information' },
    { type: 'p', text: 'We collect information in three main ways:' },
    { type: 'bullets', items: [
      'Directly from you — when you register, edit your profile, add a place, upload a photo, build an itinerary, set up a Connect profile, send a Connect message, record a voice note, use the referral feature, contact support, or submit a deletion request.',
      'Automatically — through our servers and app, which record technical and log data such as your IP address, approximate location from your IP, device information, session tokens and usage, as described above.',
      'From third parties — such as Google or Apple when you choose to sign in with them, and our mapping providers when coordinates are converted into place names and routes.',
    ] },

    { type: 'section', text: '4. How We Use Your Information' },
    { type: 'p', text: 'We use the information we collect for the following purposes:' },
    { type: 'bullets', items: [
      'To provide and operate the Service — to create and manage your account, show maps and places, build and save itineraries, verify and record check-ins, run the Connect matching and messaging features, and maintain the XP, levels, coins and referral systems.',
      'To notify you about important updates — including changes to the Service, security alerts, account or transaction notices, and responses to your requests.',
      'To contact you for marketing — for example, to tell you about offers, new features and content that may interest you. You control these communications through your notification preferences and can opt out at any time; we will always respect your choices.',
      'To improve our content and the Service — to understand how features are used, fix problems, develop new features, and make the app more useful and reliable.',
      'To display and measure ads and services — GoYo does not currently show third-party targeted advertising. If we introduce advertising or measurement in the future, we will use information to display, limit and measure the performance of such ads and services, and we will update this Policy and honour applicable consent requirements before doing so.',
      'For safety, moderation and security — to detect and prevent fraud, abuse, spam, fake accounts, tampering and prohibited content, to review reports, to secure your account (for example by recording sign-in events and device history), and to enforce our Terms of Service.',
      'To comply with the law — to meet legal obligations and respond to lawful requests from public authorities.',
    ] },

    { type: 'section', text: '5. Legal Bases for Processing (EEA/UK Users)' },
    { type: 'p', text: 'If you are in the European Economic Area or the United Kingdom, we rely on the following legal bases: performance of our contract with you (to provide the Service); your consent (for example, for device location access and certain marketing, which you can withdraw at any time); our legitimate interests (such as securing the Service, preventing abuse, and improving our features); and compliance with legal obligations.' },

    { type: 'section', text: '6. How We Share Your Information' },
    { type: 'p', text: 'We do not sell your personal information. We share it only in the limited ways described here:' },
    { type: 'sub', text: 'Service providers (sub-processors)' },
    { type: 'p', text: 'We use trusted third parties to run the Service. They may process your data only on our instructions and to provide services to us:' },
    { type: 'bullets', items: [
      'Supabase — hosts our database, which stores your account and profile data.',
      'Cloudflare R2 — stores the photos and images you upload, and the encrypted voice notes you send in Connect chats.',
      'Resend — sends our transactional emails, such as sign-in verification codes.',
      'Google and Apple — provide optional sign-in.',
      'Google Firebase Cloud Messaging — delivers notifications to your phone. A notification says what happened (“New message”) but never carries message text or other travellers’ names.',
      'OpenStreetMap — its servers send the map images (tiles) the app shows straight to your phone, so they see your phone’s IP address, as any website does. Its Nominatim service turns coordinates into place names. Map data © OpenStreetMap contributors.',
      'OSRM — calculates routes between places for your itineraries.',
      'Open-Meteo — provides weather forecasts for your itineraries and elevation for hiking routes. Our servers send it only coordinates and dates, never your name, email address or account.',
      'Oracle Cloud — provides the server infrastructure that runs our back-end.',
    ] },
    { type: 'sub', text: 'Other travellers' },
    { type: 'p', text: 'Information you choose to make public — such as your Connect profile, places you add, photos you add to a spot, ratings, and messages you send to a match — is shared with the other users it is intended for, according to the visibility settings you choose.' },
    { type: 'sub', text: 'Share links' },
    { type: 'p', text: 'When you share a spot, the link opens a public web page that anyone with the link can see. It shows only the spot’s name, description and main photo — nothing about you, or that you shared it.' },
    { type: 'sub', text: 'Analytics and advertising partners' },
    { type: 'p', text: 'We may share limited, and where possible aggregated or de-identified, information with analytics providers to understand and improve the Service, and — if we introduce advertising in the future — with advertising partners to display and measure ads. Where the law requires consent for such sharing, we will obtain it first.' },
    { type: 'sub', text: 'Legal and safety' },
    { type: 'p', text: 'We may disclose information if we believe in good faith that it is necessary to comply with a law, regulation, legal process or governmental request; to enforce our Terms; or to protect the rights, property or safety of GoYo, our users or the public.' },
    { type: 'sub', text: 'Business transfers' },
    { type: 'p', text: 'If GoYo is involved in a merger, acquisition, financing or sale of assets, your information may be transferred as part of that transaction. We will notify you of any change in ownership or use of your personal information.' },

    { type: 'section', text: '7. Cookies and Similar Technologies' },
    { type: 'p', text: 'The GoYo mobile app does not use advertising cookies. It uses on-device local storage and session tokens to keep you signed in, remember your preferences, cache content and support offline use. Our marketing website may use a small number of essential cookies needed to make the site work. Where non-essential cookies or similar technologies are used, we will ask for your consent as required by law.' },

    { type: 'section', text: "8. Age Requirement and Children's Privacy" },
    { type: 'p', text: 'You must be at least 13 years old to create a GoYo account. Connect and Offline Connect, where travellers find and message one another, are only for people aged 18 and over. We ask for your date of birth during sign-up. We will not create an account for anyone under 13, and we use your date of birth to keep Connect for adults.' },
    { type: 'p', text: 'We do not knowingly collect personal information from anyone under 13. In line with the U.S. Children’s Online Privacy Protection Act (COPPA) and similar laws elsewhere, if we learn that we have collected personal information from a child under 13, we will close the account and delete that information as quickly as possible.' },
    { type: 'p', text: 'Where local law sets a higher minimum age for consent to data processing, that higher age applies to use of the Service.' },
    { type: 'p', text: 'If you are a parent or guardian and believe a minor has provided us with personal information, please contact us at ' + PRIVACY_EMAIL + ' so we can remove it.' },

    { type: 'section', text: '9. Data Retention' },
    { type: 'p', text: 'We keep your personal information for as long as your account is active and as long as needed to provide the Service. When you ask us to delete your account, your account is first deactivated and enters a 30-day window during which it can be restored by signing back in. Once that window closes, your personal data is permanently erased — including your profile, uploaded photos, Connect profile and conversations, saved places and itineraries, ratings, check-in history and sign-in records with their IP addresses. It is not archived, and we cannot recover it for you afterwards.' },
    { type: 'p', text: 'Voice notes in Connect chats are deleted automatically 30 days after they are sent, whether or not you close your account; deleting your account removes any that remain, along with the stored files themselves.' },
    { type: 'p', text: 'Photo reports you make are kept while your account exists and are deleted with it. Reports other travellers made about your photos are kept after your account is erased, as a record of what was reported, but the photos themselves are deleted with your account.' },
    { type: 'p', text: 'When you leave a group, the messages you sent and the trips you shared stay in it. Delete a message or stop sharing a trip first if you do not want that. A group that has been closed is erased, with its messages and photo, 30 days later. A trip you stop sharing is deleted 30 days later. If a group, a message or a shared trip was reported, the report is kept, with a copy of what was reported, so that our moderators can deal with it.' },
    { type: 'p', text: 'If you leave a group, or are removed from it, you keep a read-only copy of the chat up to that moment until you delete it. Others who leave keep theirs. When the last person leaves, the group and its messages are erased 30 days later.' },
    { type: 'p', text: 'If you allow notifications, the push token for your phone is deleted when you sign out, when your account is deleted, and after 60 days without the app being opened.' },
    { type: 'p', text: 'We may retain a minimal record of a deleted account (such as the email and limited coin-integrity data) for up to 5 years to prevent fraud and abuse, protect the integrity of the coin system, and comply with legal obligations, after which the email is treated as new again. We also retain security logs, such as sign-in events, for a limited period to protect the Service. We keep backups for a limited time as part of routine operations.' },

    { type: 'section', text: '10. Your Rights and Choices' },
    { type: 'p', text: 'Depending on where you live, you may have some or all of the following rights over your personal information:' },
    { type: 'bullets', items: [
      'Access — request a copy of the personal data we hold about you.',
      'Correction — update or correct your information, much of which you can edit directly in the app.',
      'Deletion — request deletion of your account and personal data, from Account Settings in the app.',
      'Objection and restriction — object to, or ask us to restrict, certain processing.',
      'Portability — request a copy of certain data in a portable format.',
      'Opt out of marketing — turn off marketing and other notifications at any time through your notification preferences.',
      'Withdraw consent — withdraw consent you have given (for example, device location access) at any time, without affecting processing already carried out.',
    ] },
    { type: 'p', text: 'If you are a California resident, you have rights under the CCPA/CPRA, including the right to know, delete, and correct your personal information, and the right to opt out of any “sale” or “sharing” of personal information (note that we do not sell your personal information). You will not be discriminated against for exercising your rights. To exercise any right, use the in-app tools or contact us at ' + PRIVACY_EMAIL + '. We may need to verify your identity before acting on your request.' },

    { type: 'section', text: '11. Data Security' },
    { type: 'p', text: 'We take reasonable technical and organisational measures to protect your information. These include storing passwords only in hashed form, encrypting all data in transit and blocking unencrypted connections outright, encrypting Connect chats and voice notes with a key unique to each conversation, storing those keys encrypted with a secret held outside the database, requiring your fingerprint, face or device PIN before the key that opens them will be used, keeping any device passkey in your phone’s secure keystore, sanitising and validating input to block malicious content, screening and re-encoding uploaded images, cryptographically sealing sensitive ledgers to detect tampering, restricting administrative access with authenticated sessions, and rate-limiting sign-in attempts. No method of transmission or storage is completely secure, so we cannot guarantee absolute security, but we work continually to protect your data.' },

    { type: 'section', text: '12. International Data Transfers' },
    { type: 'p', text: 'GoYo and our service providers may store and process your information in countries other than the one in which you live, including countries whose data-protection laws differ from yours. Where required, we put appropriate safeguards in place for such transfers.' },

    { type: 'section', text: '13. Third-Party Links and Services' },
    { type: 'p', text: 'The Service may hand off to or link to third-party services — for example, opening a location in an external maps application. Those services are governed by their own privacy policies, and we are not responsible for their practices. We encourage you to review them.' },

    { type: 'section', text: '14. Changes to This Privacy Policy' },
    { type: 'p', text: 'We may update this Privacy Policy from time to time. When we make material changes, we will update the “Last updated” date above and, where appropriate, notify you in the app or by email. Your continued use of the Service after an update means you accept the revised Policy.' },

    { type: 'section', text: '15. Contact Us' },
    { type: 'p', text: 'If you have questions, concerns or requests about this Privacy Policy or your personal information, contact us at ' + PRIVACY_EMAIL + ' (privacy matters) or ' + CONTACT_EMAIL + ' (general support).' },
  ],
}

export const termsOfService = {
  id: 'terms',
  title: 'Terms of Service',
  subtitle:
    'These Terms of Service (“Terms”) are a legal agreement between you and GoYo (“GoYo”, “we”, “us”, or “our”) governing your use of the GoYo mobile application and related services (the “Service”). Please read them carefully. By creating an account or using the Service, you agree to these Terms and to our Privacy Policy. If you do not agree, please do not use the Service.',
  blocks: [
    { type: 'section', text: '1. Acceptance of These Terms' },
    { type: 'p', text: 'By downloading, accessing or using the Service, you confirm that you accept these Terms and agree to comply with them. If you are using the Service on behalf of another person, you represent that you are authorised to accept these Terms on their behalf.' },

    { type: 'section', text: '2. Eligibility and Age Requirements' },
    { type: 'p', text: 'You must be at least 13 years old to create an account and use GoYo. If you are under 18, or under the age of majority where you live, you may use GoYo only with the permission of a parent or guardian, who agrees to these Terms on your behalf. Where local law sets a higher minimum age for consent to data processing, that higher age applies. You must be 18 or older to use Connect and Offline Connect. By using the Service you represent and warrant that you meet these requirements. We may suspend or terminate any account we believe belongs to someone under 13, or a Connect profile we believe belongs to someone under 18.' },

    { type: 'section', text: '3. Your Account' },
    { type: 'bullets', items: [
      'You must provide accurate and complete information when you register and keep it up to date.',
      'You are responsible for keeping your login credentials secure and for all activity that happens under your account.',
      'You may not share your account, create an account for someone else without permission, or maintain multiple accounts to abuse features such as coins or referrals.',
      'Notify us promptly at ' + CONTACT_EMAIL + ' if you suspect unauthorised use of your account.',
    ] },

    { type: 'section', text: '4. Acceptable Use and Prohibited Conduct' },
    { type: 'p', text: 'You agree to use the Service lawfully and respectfully. You must not:' },
    { type: 'bullets', items: [
      'Harass, threaten, bully, defame or impersonate any person, or post hateful, sexually explicit, violent or otherwise objectionable content.',
      'Upload content that is illegal, infringes others’ rights, or that you do not have the right to share.',
      'Upload photos you have no right to share, including photos of other people shared without their consent.',
      'Submit false, misleading or fake information, including fake places, fake check-ins, fake ratings or manipulated photos.',
      'Attempt to tamper with, reverse-engineer, defeat or game the coins, XP, levels, referral or check-in systems, or GoYo’s security or moderation measures.',
      'Report a photo, a place or another traveller falsely, or to harass someone.',
      'Scrape, harvest or collect data about other users, or access the Service through unauthorised automated means.',
      'Interfere with, disrupt, overload or attempt to gain unauthorised access to the Service or its systems.',
      'Use the Service for spam, solicitation, or any commercial purpose we have not authorised.',
    ] },
    { type: 'p', text: 'We may remove content and suspend or terminate accounts that violate these rules.' },

    { type: 'section', text: '5. User Content and Your License to GoYo' },
    { type: 'p', text: 'You retain ownership of the content you create or upload, such as places, photos, reviews, itineraries and messages (“User Content”). By submitting User Content, you grant GoYo a worldwide, non-exclusive, royalty-free licence to host, store, reproduce, adapt, publish and display that content solely for the purpose of operating, providing and promoting the Service. You represent that you have the rights necessary to grant this licence and that your User Content does not violate any law or third-party right. You are solely responsible for your User Content, and we may review, moderate or remove it at our discretion.' },

    { type: 'section', text: '6. Community Features and Connect Safety' },
    { type: 'p', text: 'Connect lets adult travellers discover and message one another. You must be 18 or older to use it, and you agree to treat other users with respect and to follow our community rules. You can report or block users, and we use automated and manual moderation to help keep the community safe.' },
    { type: 'p', text: 'You can chat in groups of up to 50 people. Only the people who run a group can invite others, and you decide whether to join. The people who run a group can remove members and delete messages. We may rename or close a group, or remove its photo, if it breaks our community rules. Do not use a name that suggests a group is run by GoYo.' },
    { type: 'p', text: 'Important safety notice: GoYo does not conduct background checks on users and cannot guarantee the identity, intentions or conduct of anyone you meet through the Service. You are solely responsible for your interactions with other users. Always exercise caution, meet in public places, and take sensible precautions when meeting anyone in person. GoYo is not responsible for the conduct of any user, online or offline.' },

    { type: 'section', text: '7. Spot Photos, Photo Safety and Reports' },
    { type: 'p', text: 'Once you have completed a spot, you can add up to three photos of it. They are shown on that spot to other travellers, and you can replace or delete your own photos at any time.' },
    { type: 'p', text: 'Every photo you upload — spot photos, your profile picture and Connect photos — is checked automatically for sexually explicit content, first on your phone and again on our servers. A photo the check finds explicit is refused. A spot photo the check is unsure about is held for review, and until the GoYo team has looked at it only you can see it; a profile or Connect photo the check is unsure about is refused. Automated checks can make mistakes either way. If one of your photos is refused or held in error, contact us at ' + CONTACT_EMAIL + '.' },
    { type: 'p', text: 'You can report a spot photo for one of these reasons: wrong place, poor image quality, pornography or explicit content, hate speech or graphic violence, spam, or a copyright or legal issue. We review every report and may keep, hide or remove the photo, and we may reply to you in the app. A photo that several travellers report is hidden while we review it.' },

    { type: 'section', text: '8. Sharing Spots' },
    { type: 'p', text: 'Once you have completed a spot, you can share a link to it. Anyone with the link can open a public web page on goyonders.com showing the spot’s name, description and main photo, with a way to open it in GoYo. The page does not say who shared it. Only spots that are public in GoYo can be shared, and a link stops showing a spot once it is no longer public.' },

    { type: 'section', text: '9. GoYo Coins, XP, and Virtual Items' },
    { type: 'bullets', items: [
      'GoYo Coins, XP and levels are virtual, in-app items that you earn through activity in the Service. They have no monetary value.',
      'Virtual items are not your property, cannot be bought, sold, transferred, cashed out or exchanged for money or anything of value, and are personal to your account.',
      'We may adjust, revoke, expire, reset or discontinue virtual items and the rules for earning them at any time, including where we detect abuse, error or tampering.',
      'Attempting to manipulate or forge balances is a breach of these Terms and may result in loss of virtual items and account termination.',
    ] },

    { type: 'section', text: '10. Location-Based Features and Check-Ins' },
    { type: 'p', text: 'Some features rely on your device location. To complete a spot you must be within 150 metres of it, or within 200 metres of wide-area spots such as beaches, waterfalls and caves. Location data can be inaccurate, and the availability of a feature does not guarantee it will work everywhere. Always follow local laws and use good judgement — never use the app in a way that is unsafe or distracts you while driving or travelling. You are responsible for your own safety and for complying with local rules at the places you visit.' },
    { type: 'p', text: 'Outdoor spots — including trails, caves, waterfalls, beaches and mountains — carry real risks. Trailheads, hiking routes, distances and elevation shown in GoYo are guides only and may be incomplete or out of date. Check conditions, weather, tides and access before you go, stay within your experience and fitness, and never enter a cave or other hazardous place without the right equipment and knowledge.' },

    { type: 'section', text: '11. Third-Party Services and Map Data' },
    { type: 'p', text: 'The Service integrates third-party services, including map data and map images from OpenStreetMap (Map data © OpenStreetMap contributors), place-name lookup from Nominatim, routing from OSRM, weather forecasts and elevation from Open-Meteo, sign-in from Google and Apple, and external navigation apps. Your use of those services may be subject to their own terms and policies. We are not responsible for third-party services or content, and their inclusion does not imply endorsement.' },

    { type: 'section', text: '12. Photo and Data Credits' },
    { type: 'p', text: 'Some of the photos and data in the Service and on our website were made by others. The main photos of spots come from free-licence image libraries, and the photographs on our website come from Unsplash; each is used under its creator’s licence. Map data is © OpenStreetMap contributors, available under the Open Database License, and weather and elevation data are by Open-Meteo.com, under CC BY 4.0.' },
    { type: 'p', text: 'Every creator is credited, with their licence, on our credits page, which we keep up to date as photos are added. If you made a photo shown in the Service and its credit is wrong or missing, or you want it removed, contact us at ' + CONTACT_EMAIL + '.' },
    { type: 'link', text: 'Photo and data credits: goyonders.com/credits', href: 'https://goyonders.com/credits' },

    { type: 'section', text: '13. Intellectual Property' },
    { type: 'p', text: 'The Service, including the GoYo name, logo, software, design and content we provide (excluding User Content and the third-party photos and data described in section 12), is owned by GoYo or its licensors and is protected by intellectual-property laws. We grant you a limited, personal, non-exclusive, non-transferable, revocable licence to use the Service for its intended purpose. You may not copy, modify, distribute, sell or create derivative works from the Service except as expressly permitted.' },

    { type: 'section', text: '14. Disclaimers' },
    { type: 'p', text: 'The Service is provided “as is” and “as available” without warranties of any kind, whether express or implied, including any implied warranties of merchantability, fitness for a particular purpose and non-infringement. We do not warrant that the Service will be uninterrupted, secure or error-free, or that place information, ratings, routes, distances or location features are accurate, complete or current. Opening hours, weather forecasts and travel times — public-transport times in particular, which are estimates — may be wrong or out of date. GoYo does not hold verified accessibility or dietary information for most places: where you ask for step-free access, short walks or a dietary need, we flag the places we cannot vouch for, and you should check with the place before relying on it. You use the Service, and travel, at your own risk.' },

    { type: 'section', text: '15. Limitation of Liability' },
    { type: 'p', text: 'To the maximum extent permitted by law, GoYo and its officers, employees and partners will not be liable for any indirect, incidental, special, consequential or punitive damages, or any loss of data, profits, goodwill or other intangible losses, arising out of or relating to your use of (or inability to use) the Service. To the extent liability cannot be excluded, our total liability to you for all claims relating to the Service is limited to the greater of the amount you paid us (if any) in the 12 months before the claim, or USD 50. Some jurisdictions do not allow certain limitations, so some of these may not apply to you.' },

    { type: 'section', text: '16. Indemnification' },
    { type: 'p', text: 'You agree to indemnify and hold harmless GoYo from and against any claims, damages, losses and expenses (including reasonable legal fees) arising out of or connected with your User Content, your use of the Service, your violation of these Terms, or your violation of any law or the rights of another person.' },

    { type: 'section', text: '17. Suspension and Termination' },
    { type: 'p', text: 'You may stop using the Service and delete your account at any time from Account Settings. We may suspend or terminate your access, remove content, or limit features if you breach these Terms, if we are required to by law, or to protect the Service or other users. Provisions that by their nature should survive termination — such as ownership, disclaimers, limitation of liability and indemnification — will continue to apply.' },

    { type: 'section', text: '18. Changes to the Service and These Terms' },
    { type: 'p', text: 'We are continually improving the Service and may add, change or remove features at any time. We may also update these Terms from time to time. When we make material changes, we will update the “Last updated” date and, where appropriate, notify you in the app or by email. Your continued use of the Service after an update means you accept the revised Terms.' },

    { type: 'section', text: '19. Governing Law and Dispute Resolution' },
    { type: 'p', text: 'These Terms are governed by the laws of England and Wales, without regard to conflict-of-laws principles, and you agree to the exclusive jurisdiction of the courts of England and Wales for any dispute, except where mandatory local law gives you the right to bring proceedings in your own country. We encourage you to contact us first at ' + CONTACT_EMAIL + ' so we can try to resolve any concern informally.' },

    { type: 'section', text: '20. Contact Us' },
    { type: 'p', text: 'If you have any questions about these Terms, contact us at ' + CONTACT_EMAIL + '.' },
  ],
}

// Google Play requires apps that let people create an account to publish a
// deletion route reachable WITHOUT the app — someone who has uninstalled, lost
// their phone, or cannot sign in must still be able to ask. The in-app path
// (Profile → Account settings → Login and security → Delete account) satisfies
// the in-app half; this page is the off-app half, and its URL is what goes in
// the Play Console Data safety form.
export const dataDeletion = {
  id: 'delete-account',
  title: 'Delete Your GoYo Account',
  subtitle:
    'You can ask us to delete your GoYo account and the personal data attached to it at any time. This page explains how to do it from inside the app, how to do it if you no longer have the app installed, exactly what is removed, and what we are required to keep and for how long.',
  blocks: [
    { type: 'section', text: '1. Deleting from inside the app' },
    { type: 'p', text: 'This is the quickest route and needs no waiting on us.' },
    { type: 'bullets', items: [
      'Open GoYo and go to the Profile tab.',
      'Tap “Account settings”.',
      'Tap “Login and security”.',
      'Tap “Delete account” and confirm. You can add a reason, but it is optional.',
    ] },
    { type: 'p', text: 'Your account is deactivated immediately: you are signed out, your Connect profile stops appearing to other travellers, and nobody can message you.' },

    { type: 'section', text: '2. Deleting if you no longer have the app' },
    { type: 'p', text: 'If you have uninstalled GoYo, lost access to your device, or cannot sign in, email us from the address on your GoYo account and we will process the request for you:' },
    { type: 'bullets', items: [
      'Send an email to ' + PRIVACY_EMAIL + ' with the subject “Delete my account”.',
      'Send it from the email address you signed up with, so we can confirm the request is genuinely yours.',
      'You do not need to give a reason.',
    ] },
    { type: 'p', text: 'We will confirm by email once the deletion has been actioned, normally within 30 days and usually far sooner. We will never ask you for your password.' },

    { type: 'section', text: '3. What is deleted' },
    { type: 'p', text: 'Once the 30-day restore window described below has passed, we permanently erase the personal data we hold about you, including:' },
    { type: 'bullets', items: [
      'Your account and identity data: email address, username, password hash, name, date of birth, gender, phone number and address.',
      'Your profile photo and any photos you uploaded when checking in to places — the image files themselves are deleted from our storage, not just unlinked.',
      'Your Connect profile: display name, bio, interests, photos and home location.',
      'Your Connect conversations: your matches and the messages in them are deleted for both people. A conversation with a deleted account cannot be continued, so it is not kept on the other person’s side either.',
      'Your groups: you are removed from every group, the messages you sent in them are emptied, any group photo you added is removed, and the trips you shared are deleted. The groups themselves stay for the other people in them. A trip that somebody saved on their phone before then stays with them.',
      'Your likes, passes, intro messages, blocks and notifications in Connect.',
      'Your saved places, saved itineraries, ratings and check-in history. Ratings you left are removed and the affected places’ average scores are recalculated without them.',
      'Your device and sign-in history, including the IP addresses recorded against sign-ins.',
      'Your referral records and any account-deletion request you submitted, including the reason you gave.',
    ] },

    { type: 'section', text: '4. What we keep, and for how long' },
    { type: 'p', text: 'We are open about the fact that deletion is not instantaneous, because a short grace period protects you from losing an account by accident and a small amount of data has to survive for the Service to work fairly and lawfully.' },
    { type: 'bullets', items: [
      'A 30-day restore window: for 30 days after deletion you can bring the account back simply by signing in again. Nothing is permanently destroyed during this period, and we tell you this in the app before you confirm. Once the 30 days are up, the data listed above is erased for good — it is not archived, and we cannot recover it for you afterwards.',
      'A deletion record kept for up to 5 years: we retain a minimal record that an account with your email address existed and was deleted. This exists to stop the virtual GoYo Coin economy being abused by repeatedly deleting and re-creating an account to mint new coins, and to allow restoration. After 5 years this record is purged automatically and the email address becomes new to us again.',
      'Places you added to the public map: these remain, because other travellers rely on them, but they are no longer attributed to you — your name and account are removed from them.',
      'Reports you filed about another traveller: the report itself is kept so we can act on what it says about that person, but your identity is stripped from it.',
      'Records we are legally required to keep, such as security and audit logs, for as long as the law requires.',
    ] },

    { type: 'section', text: '5. If you only want some of your data removed' },
    { type: 'p', text: 'You do not have to delete the whole account to change things. In the app you can edit or clear your profile details, remove individual photos, delete saved places and itineraries, and turn off your Connect profile so it no longer appears in Discover. If you want a copy of your data, or want a specific item erased rather than the whole account, email ' + PRIVACY_EMAIL + ' and we will help.' },

    { type: 'section', text: '6. Questions' },
    { type: 'p', text: 'Any questions about deletion, retention or your privacy rights can go to ' + PRIVACY_EMAIL + '. Our full Privacy Policy explains everything we collect and why.' },
  ],
}

export const legalDocs = {
  privacy: privacyPolicy,
  terms: termsOfService,
  'delete-account': dataDeletion,
}
