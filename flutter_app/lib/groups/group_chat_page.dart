/// The chat of a group.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../app_theme.dart';
import '../services/connect_crypto.dart';
import '../services/connect_service.dart';
import '../services/message_filter.dart';
import '../services/server_time.dart';
import '../trips/saved_trip_picker.dart';
import '../trips/shared_trip.dart';
import '../trips/trip_actions.dart';
import '../trips/trip_share_api.dart';
import '../widgets/action_popover.dart';
import '../widgets/message_bubble.dart';
import '../widgets/report_reasons.dart';
import '../widgets/soft.dart';
import 'close_page.dart';
import 'group_api.dart';
import 'group_details_page.dart';
import 'group_lines.dart';
import 'group_models.dart';
import 'group_tiles.dart';
import 'kept_group.dart';

/// Words that are still on their way, or did not get there.
class _Outgoing {
  _Outgoing(this.words, this.replyTo);

  final String words;
  final GroupMessage? replyTo;

  /// The same for every try, so that the group reads it once.
  final String clientId = newClientId();
  bool failed = false;
}

class GroupChatPage extends StatefulWidget {
  const GroupChatPage({super.key, required this.ref, this.kept});

  final String ref;

  /// What the chat list knows of it when they are out of the group already.
  final KeptGroup? kept;

  @override
  State<GroupChatPage> createState() => _GroupChatPageState();
}

class _GroupChatPageState extends State<GroupChatPage>
    with WidgetsBindingObserver {
  static const _api = GroupApi();

  /// As in the chat of two (_ChatScreen).
  static const _editWindow = Duration(minutes: 10);

  final _input = TextEditingController();
  final _addKey = GlobalKey();
  final _focus = FocusNode();
  final _scroll = ScrollController();

  GroupDetails? _details;

  /// Not null once they are out of the group: then the chat is there to read,
  /// and nothing can be done in it. By the word of the newest page of it.
  late KeptGroup? _kept = widget.kept;

  /// By number, which is the order they are shown in.
  final Map<int, GroupMessage> _messages = {};

  /// Those that are only quoted.
  final Map<int, GroupMessage> _quoted = {};

  /// What the sealed ones say, by the blob, which an edit changes.
  final Map<String, String> _words = {};
  final List<_Outgoing> _outbox = [];

  bool _loaded = false;
  bool _locked = false;
  String? _failure;
  bool _hasOlder = false;
  bool _loadingOlder = false;
  bool _olderFailed = false;
  bool _sending = false;
  bool _closed = false;
  int _lastRead = 0;

  GroupMessage? _replyingTo;
  GroupMessage? _editing;
  bool _saving = false;

  /// What was being written when they began to edit another message.
  String _draft = '';

  StreamSubscription<Map<String, dynamic>>? _events;
  Timer? _soon;

  /// Reloads go one after another, so an older answer never lands on a newer.
  Future<void>? _reloading;
  bool _again = false;

  /// Everything up to this number has been read, or was told as it happened.
  /// Null until the first page.
  int? _known;

  /// How often this phone may have missed something, by the server's word.
  int _gaps = 1;
  int _gapsClosed = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    ConnectCrypto.lockState.addListener(_onLockChanged);
    _events = ConnectService.instance.events.listen(_onEvent);
    _scroll.addListener(_onScroll);
    _start();
  }

  /// From a notification this can be the first page of all, before Connect has
  /// said whose keys these are and whether they lock their messages.
  Future<void> _start() async {
    final prefs = await SharedPreferences.getInstance();
    final email = prefs.getString('user_email') ?? '';
    if (email.isNotEmpty) await ConnectCrypto.bindAccount(email);
    await _reload();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    ConnectCrypto.lockState.removeListener(_onLockChanged);
    _events?.cancel();
    _soon?.cancel();
    _input.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  // ── Reading ───────────────────────────────────────────────────────────────

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _reload();
  }

  /// lockState tells of it when this opened them. When they were open already it
  /// says nothing, and the page has to read by itself.
  Future<void> _unlock() async {
    final open =
        await ConnectCrypto.unlock(reason: 'Unlock your Connect messages');
    if (open && _reloading == null) await _reload();
  }

  void _onLockChanged() {
    if (!mounted) return;
    if (ConnectCrypto.isUnlocked) {
      _reload();
    } else {
      _lock();
    }
  }

  /// Nothing readable stays, on the screen or behind it.
  void _lock() => setState(() {
        _locked = true;
        _loaded = true;
        _failure = null;
        _messages.clear();
        _known = null;
        _quoted.clear();
        _words.clear();
        _replyingTo = null;
        if (_editing != null) {
          _editing = null;
          _input.text = _draft;
        }
      });

  void _onEvent(Map<String, dynamic> event) {
    if (!mounted || _closed) return;
    if (event['type'] == ConnectService.ready) {
      _gaps++;
      _reload();
      return;
    }
    if (event['ref'] != widget.ref) return;
    // A page on its way was made before this, so it is read once more.
    if (event['type'] == 'group_message_changed') _outdate();
    final message = GroupMessage.fromJson(event['message']);
    switch (event['type']) {
      // Who is in it, what it is called, or whether they still are.
      case 'group_changed':
        _reloadSoon();
      case 'group_message' when message != null:
        _take(message);
      // One further back than has been loaded is not shown, so nothing changes.
      case 'group_message_changed'
          when message != null &&
              (_messages.containsKey(message.id) ||
                  _quoted.containsKey(message.id)):
        _take(message);
    }
  }

  /// Take in a message that was sent or changed while the page was open.
  Future<void> _take(GroupMessage message) async {
    if (!ConnectCrypto.isUnlocked) return;
    if (!await _open([message]) || !mounted) return;
    final known = _messages[message.id] ?? _quoted[message.id];
    final taken = message.withLiked(message.liked ?? known?.liked);
    // Something it answers, or something before it, has not been seen here.
    final quote = message.replyToId;
    if (quote != null &&
        !_messages.containsKey(quote) &&
        !_quoted.containsKey(quote)) {
      _reloadSoon();
    }
    // The server tells of a message even when it could not add its trip.
    if (message.trip == null && looksLikeTrip(_said(message))) _reloadSoon();
    setState(() {
      if (_quoted.containsKey(message.id)) _quoted[message.id] = taken;
      if (known == null || _messages.containsKey(message.id)) {
        _messages[message.id] = taken;
        final upTo = _known;
        if (upTo != null && _gapsClosed == _gaps && message.id > upTo) {
          _known = message.id;
        }
      }
      _outbox.removeWhere((o) => o.clientId == message.clientId);
    });
    _markRead();
  }

  void _outdate() {
    if (_reloading != null) _again = true;
  }

  void _reloadSoon() {
    if (_soon?.isActive ?? false) return;
    _soon = Timer(ConnectService.burst, _reload);
  }

  /// Read the group and its newest messages again.
  Future<void> _reload() async {
    if (_reloading != null) {
      _again = true;
      return _reloading;
    }
    final run = _reloading = () async {
      do {
        _again = false;
        await _reloadOnce();
      } while (_again && mounted && !_closed);
    }();
    try {
      await run;
    } finally {
      _reloading = null;
    }
  }

  Future<void> _reloadOnce() async {
    if (_closed || !mounted) return;
    final gaps = _gaps;
    try {
      if (!ConnectCrypto.isUnlocked) {
        _lock();
        // The name over the panel is no secret: the list shows it.
        if (_kept == null && !await _loadDetails()) {
          final page = await _api.messages(widget.ref);
          if (mounted) setState(() => _kept = page.kept);
        }
        return;
      }
      var (page, inIt) = await (
        _api.messages(widget.ref),
        // Whoever is out of a group is told nothing about it.
        _kept == null ? _loadDetails() : Future.value(false),
      ).wait;
      if (page.kept == null && !inIt && !await _loadDetails()) {
        // Taken out between the two answers, perhaps: then they keep the chat.
        page = await _api.messages(widget.ref);
        if (page.kept == null) {
          _leavePage();
          return;
        }
      }
      if (!await _open([...page.messages, ...page.replies.values])) return;
      if (!mounted || _closed) return;
      setState(() {
        if ((page.kept == null) != (_kept == null)) _startAgain();
        _kept = page.kept;
        final oldest = page.messages.firstOrNull?.id;
        final known = _known;
        // Away for longer than a page: what lies between was never seen, so
        // what is older goes too and comes back as they scroll to it.
        if (known == null ||
            (page.hasMore && oldest != null && oldest > known)) {
          _messages.removeWhere((id, _) => oldest != null && id < oldest);
          _hasOlder = page.hasMore;
        }
        for (final m in page.messages) {
          _messages[m.id] = m;
        }
        // What was told since counts only if nothing was missed again.
        _known = (gaps == _gaps ? _newest : page.messages.lastOrNull?.id) ??
            known ??
            0;
        _gapsClosed = gaps;
        _quoted.addAll(page.replies);
        _outbox.removeWhere(
            (o) => page.messages.any((m) => m.clientId == o.clientId));
        _lastRead = page.lastReadId ?? _lastRead;
        _locked = false;
        _loaded = true;
        _failure = null;
      });
      _markRead();
    } on GroupFailure catch (e) {
      _onFailure(e);
    } on ParallelWaitError<(GroupPage?, bool?), (AsyncError?, AsyncError?)>
        catch (e) {
      final error = e.errors.$1?.error ?? e.errors.$2?.error;
      if (error is! GroupFailure) rethrow;
      _onFailure(error);
    }
  }

  /// They are out of the group, or in it again: what is on the page was read as
  /// the other, and what they were doing in it is over.
  void _startAgain() {
    _messages.clear();
    _quoted.clear();
    _known = null;
    _outbox.clear();
    _replyingTo = _editing = null;
    _input.clear();
    _focus.unfocus();
  }

  /// Why the newest page did not come.
  void _onFailure(GroupFailure e) {
    if (!mounted) return;
    if (e.gone) {
      _leavePage();
      return;
    }
    setState(() {
      _loaded = true;
      // With something to read on the screen it is only out of date, and the
      // next event or the way back to the app tries again.
      _failure = _messages.isEmpty ? e.message : null;
    });
  }

  /// False when there is no such group for them. They may still have its chat.
  Future<bool> _loadDetails() async {
    final GroupDetails details;
    try {
      details = await _api.details(widget.ref);
    } on GroupFailure catch (e) {
      return !e.gone;
    }
    if (mounted) setState(() => _details = details);
    return true;
  }

  /// From the details page, which may be closed again before it is over.
  void _onLeaving(Leaving how) {
    if (!mounted) return;
    _closed = how != Leaving.failed;
    if (how == Leaving.failed) {
      _gaps++; // Nothing was listened to meanwhile.
      _reload();
    } else if (how == Leaving.left) {
      closePage(context);
    }
  }

  /// There is no such group for them, nor a chat they kept of it.
  void _leavePage() {
    if (_closed) return;
    _closed = true;
    final messenger = ScaffoldMessenger.of(context);
    // With whatever is open over the page, which is about the group too.
    closePage(context);
    // At once, whatever is still being said.
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(
          content:
              Text("You're not in this group any more, or it was closed.")));
  }

  static const _unreadable = "Message can't be read on this device";
  static const _notYet = "Message couldn't be opened just now";

  /// Open the words of those that are sealed. False when the lock shut.
  Future<bool> _open(Iterable<GroupMessage> messages) async {
    var noKey = false;
    try {
      for (final m in messages) {
        final blob = m.text;
        if (!m.encrypted || blob == null) continue;
        final before = _words[blob];
        if (before != null && before != _notYet) continue;
        if (noKey) {
          _words[blob] = _notYet;
          continue;
        }
        try {
          final words = await ConnectCrypto.decryptGroup(
              widget.ref, m.keyVersion ?? 0, blob);
          _words[blob] = words ?? _unreadable;
        } on GroupFailure {
          // The others need the same key. One request was enough.
          noKey = true;
          _words[blob] = _notYet;
        }
      }
      return ConnectCrypto.isUnlocked;
    } on ConnectLockedException {
      return false;
    }
  }

  /// What a message says, for the eye. Null when there is nothing to quote.
  String _said(GroupMessage m) {
    if (m.hidden) return groupHiddenLine;
    if (m.deleted) return groupDeletedLine;
    if (m.changedAfter) return groupChangedLine;
    final text = m.text ?? '';
    return m.encrypted ? _words[text] ?? _notYet : text;
  }

  bool _readable(GroupMessage m) {
    if (m.system || m.hidden || m.deleted || m.changedAfter) return false;
    final said = _said(m);
    return said.isNotEmpty && said != _notYet && said != _unreadable;
  }

  int? get _newest => _messages.isEmpty
      ? null
      : _messages.keys.reduce((a, b) => a > b ? a : b);

  /// They have seen the newest, unless something lies over the page.
  Future<void> _markRead() async {
    final newest = _newest;
    if (newest == null || newest <= _lastRead || _locked || !mounted) return;
    if (_kept != null) return;
    final state = WidgetsBinding.instance.lifecycleState;
    if (state != null && state != AppLifecycleState.resumed) return;
    final before = _lastRead;
    _lastRead = newest;
    try {
      await _api.read(widget.ref, newest);
    } on GroupFailure {
      // Not said: it costs them a number in a list, and the next one tries.
      if (_lastRead == newest) _lastRead = before;
    }
  }

  void _onScroll() {
    // Upside down, so the oldest is at the end.
    if (_scroll.position.extentAfter < 600 && !_olderFailed) _loadOlder();
  }

  Future<void> _loadOlder() async {
    if (!_hasOlder || _loadingOlder || _messages.isEmpty) return;
    setState(() {
      _loadingOlder = true;
      _olderFailed = false;
    });
    final oldest = _messages.keys.reduce((a, b) => a < b ? a : b);
    try {
      final page = await _api.messages(widget.ref, before: oldest);
      if (!await _open([...page.messages, ...page.replies.values])) return;
      // Dropped meanwhile: this page would leave a hole after it.
      if (!mounted || !_messages.containsKey(oldest)) return;
      setState(() {
        for (final m in page.messages) {
          _messages.putIfAbsent(m.id, () => m);
        }
        _quoted.addAll(page.replies);
        _hasOlder = page.hasMore;
      });
    } on GroupFailure catch (e) {
      if (e.gone) {
        unawaited(_reload());
      } else if (mounted) {
        setState(() => _olderFailed = true);
      }
    } finally {
      if (mounted) setState(() => _loadingOlder = false);
    }
  }

  // ── Writing ───────────────────────────────────────────────────────────────

  void _say(String line) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(line)));
  }

  Future<void> _send() async {
    final words = _input.text.trim();
    if (words.isEmpty || _saving) return;
    // Sealed, the server cannot look at it, so this is the only look it gets.
    if (MessageFilter.isInappropriate(words)) {
      _say('That message breaks the community guidelines.');
      return;
    }
    if (!await ConnectCrypto.unlock(
        reason: 'Confirm it is you before sending')) {
      _say('Not sent — unlock to use this chat.');
      return;
    }
    if (!mounted) return;
    final editing = _editing;
    if (editing != null) {
      await _saveEdit(editing, words);
      return;
    }
    setState(() {
      _outbox.add(_Outgoing(words, _replyingTo));
      _replyingTo = null;
      _input.clear();
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
    unawaited(_deliver());
  }

  /// Send what is waiting, one after another, so that they arrive in the order
  /// they were written.
  Future<void> _deliver() async {
    if (_sending) return;
    _sending = true;
    final messenger = ScaffoldMessenger.of(context);
    // For when the page is gone, and the line that says so with it.
    void sayUnsent() => messenger.showSnackBar(const SnackBar(
        content: Text('Your last group message was not sent.')));
    try {
      while (true) {
        final next = _outbox.where((o) => !o.failed).firstOrNull;
        if (next == null) return;
        try {
          final sent = await _sealed(
            next.words,
            (sealed, version) => _api.send(widget.ref,
                sealed: sealed,
                keyVersion: version,
                clientId: next.clientId,
                replyToId: next.replyTo?.id),
          );
          _outbox.remove(next);
          if (sent.text != null) _words[sent.text!] = next.words;
          if (!mounted) continue;
          setState(() {
            _messages[sent.id] = sent.withLiked(sent.liked ?? false);
          });
        } on ConnectLockedException {
          next.failed = true;
          if (!mounted) return sayUnsent();
          setState(() {});
        } on GroupFailure catch (e) {
          next.failed = true;
          if (!mounted) return sayUnsent();
          if (e.gone) {
            unawaited(_reload());
            return;
          }
          setState(() {});
          if (!e.offline) _say(e.message);
        }
      }
    } finally {
      _sending = false;
    }
  }

  /// Seal [words] and hand them to [send]. When the group has changed its key
  /// meanwhile, once more with the new one.
  Future<T> _sealed<T>(String words,
      Future<T> Function(String sealed, int version) send) async {
    final first = await ConnectCrypto.encryptGroup(widget.ref, words);
    try {
      return await send(first.text, first.keyVersion);
    } on GroupFailure catch (e) {
      if (!e.keyChanged) rethrow;
      await ConnectCrypto.refreshGroupKey(widget.ref);
      final again = await ConnectCrypto.encryptGroup(widget.ref, words);
      return send(again.text, again.keyVersion);
    }
  }

  void _retry(_Outgoing item) {
    setState(() => item.failed = false);
    _deliver();
  }

  void _unsentActions(_Outgoing item, Rect rect, Widget lifted) =>
      ActionPopover.show(
        context: context,
        liftedRect: rect,
        liftedChild: lifted,
        actions: [
          PopoverAction(
            icon: Icons.refresh_rounded,
            label: 'Try again',
            onSelected: () => _retry(item),
          ),
          PopoverAction(
            icon: Icons.delete_rounded,
            label: 'Delete',
            destructive: true,
            onSelected: () => setState(() => _outbox.remove(item)),
          ),
        ],
      );

  void _startEdit(GroupMessage m) => setState(() {
        if (_editing == null) _draft = _input.text;
        _editing = m;
        _replyingTo = null;
        _input.text = _said(m);
        _focus.requestFocus();
      });

  void _endEdit() => setState(() {
        _editing = null;
        _input.text = _draft;
      });

  Future<void> _saveEdit(GroupMessage m, String words) async {
    if (words == _said(m)) {
      _endEdit();
      return;
    }
    setState(() => _saving = true);
    try {
      final saved = await _sealed(
        words,
        (sealed, version) =>
            _api.edit(widget.ref, m.id, sealed: sealed, keyVersion: version),
      );
      if (!mounted) return;
      if (saved.text != null) _words[saved.text!] = words;
      setState(() {
        _messages[m.id] = saved.withLiked(saved.liked ?? m.liked);
        _saving = false;
      });
      _outdate();
      _endEdit();
    } on ConnectLockedException {
      _say('Not saved — unlock to use this chat.');
    } on GroupFailure catch (e) {
      if (!e.gone) {
        _say(e.message);
      } else if (mounted) {
        // The message, or the group, of which the reload tells. What they wrote
        // stays, so that they can send it as a new one.
        setState(() {
          _editing = null;
          _input.text = [if (_draft.isNotEmpty) _draft, words].join('\n');
        });
        await _reload();
        // Out of the group, the chat says so itself.
        if (_kept == null && !_closed) {
          _say('Not saved: that message was deleted.');
        }
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _toggleLike(GroupMessage m) async {
    if (m.deleted || m.system || m.hidden) return;
    final want = m.liked != true;
    void show(bool liked, int likes) {
      final now = _messages[m.id];
      if (!mounted || now == null) return;
      setState(() => _messages[m.id] =
          now.withLiked(liked, likes: likes < 0 ? 0 : likes));
      _outdate();
    }

    // At once, and put right by the answer.
    show(want, m.likes + (want ? 1 : -1));
    HapticFeedback.selectionClick();
    try {
      final now = await _api.like(widget.ref, m.id, liked: want);
      show(now.liked, now.likes);
    } on GroupFailure {
      show(m.liked == true, m.likes);
    }
  }

  Future<void> _delete(GroupMessage m) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete this message?'),
        content: const Text('It will be removed for everybody in the group. '
            'They will see that a message was deleted.'),
        actions: [
          SoftButton.tertiary(
            label: 'Cancel',
            compact: true,
            onPressed: () => Navigator.pop(ctx, false),
          ),
          SoftButton.destructive(
            label: 'Delete',
            compact: true,
            onPressed: () => Navigator.pop(ctx, true),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await _api.delete(widget.ref, m.id);
    } on GroupFailure catch (e) {
      if (!e.gone) {
        _say(e.message);
        return;
      }
    }
    _reload();
  }

  Future<void> _report(GroupMessage m) async {
    final reason = await askReportReason(context,
        title: 'Report this message', quoted: _said(m));
    if (reason == null || !mounted) return;
    try {
      await _api.reportMessage(widget.ref, m.id, reason: reason);
      _say('Reported. Our team will review this message.');
    } on GroupFailure catch (e) {
      // Said, so that nobody waits for an answer to a report we never got.
      _say('Not reported. ${e.message}');
    }
  }

  void _actions(GroupMessage m, Rect rect, Widget lifted) {
    final age = ServerTime.since(m.createdAt);
    final over = _kept != null;
    final recent = !over && m.mine && age != null && age <= _editWindow;
    final readable = _readable(m);
    final admin = !over && (_details?.group.isAdmin ?? false);
    final trip = m.trip;
    final actions = [
      if (!m.deleted) ...[
        if (!over) PopoverAction(
          icon: m.liked == true
              ? Icons.favorite_rounded
              : Icons.favorite_border_rounded,
          label: m.liked == true ? 'Unlike' : 'Like',
          onSelected: () => _toggleLike(_messages[m.id] ?? m),
        ),
        if (!over) PopoverAction(
          icon: Icons.reply_rounded,
          label: 'Reply',
          onSelected: () => _reply(m),
        ),
        // Of a chat that is over, only their own is still to be opened.
        if (trip != null && (!over || trip.mine))
          ...tripActions(context, trip,
              messageId: m.id,
              group: true,
              origin: rect,
              onStopped: _reload),
        if (readable && trip == null)
          PopoverAction(
            icon: Icons.copy_rounded,
            label: 'Copy',
            onSelected: () async {
              await Clipboard.setData(ClipboardData(text: _said(m)));
              _say('Copied');
            },
          ),
        if (recent && readable && trip == null)
          PopoverAction(
            icon: Icons.edit_rounded,
            label: 'Edit',
            onSelected: () => _startEdit(m),
          ),
        if (!m.mine)
          PopoverAction(
            icon: Icons.flag_rounded,
            label: 'Report',
            onSelected: () => _report(m),
          ),
        if (recent || admin)
          PopoverAction(
            icon: Icons.delete_rounded,
            label: 'Delete',
            destructive: true,
            onSelected: () => _delete(m),
          ),
      ],
    ];
    if (actions.isEmpty) return;
    ActionPopover.show(
        context: context,
        liftedRect: rect,
        liftedChild: lifted,
        actions: actions);
  }

  Future<void> _openTrip(GroupMessage m) async {
    final discuss =
        await openSharedTrip(context, m.trip!, canDiscuss: _kept == null);
    if (discuss && mounted && !_locked) _reply(_messages[m.id] ?? m);
  }

  Future<void> _shareSaved() async {
    final sent = await shareSavedTrip(context,
        anchorKey: _addKey,
        to: TripChat.group(widget.ref, _details?.group.name ?? 'This group',
            photoUrl: _details?.group.photoUrl,
            people: _details?.group.people));
    if (!sent || !mounted) return;
    await _reload();
    if (mounted && _scroll.hasClients) _scroll.jumpTo(0);
  }

  Future<void> _deleteKept(KeptGroup kept) async {
    if (!await deleteKeptChat(context, kept) || !mounted) return;
    _closed = true;
    closePage(context);
  }

  void _reply(GroupMessage m) {
    if (m.deleted || _kept != null) return;
    if (_editing != null) _endEdit();
    setState(() => _replyingTo = m);
    _focus.requestFocus();
  }

  Future<void> _confirmLeavingUnsent() async {
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Leave without sending?'),
        content: const Text("A message here wasn't sent. If you leave now, it "
            'is gone.'),
        actions: [
          SoftButton.tertiary(
            label: 'Stay',
            compact: true,
            onPressed: () => Navigator.pop(ctx, false),
          ),
          SoftButton.destructive(
            label: 'Leave',
            compact: true,
            onPressed: () => Navigator.pop(ctx, true),
          ),
        ],
      ),
    );
    if (go != true || !mounted) return;
    setState(() => _outbox.removeWhere((o) => o.failed));
    // Once PopScope has heard of it.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Navigator.pop(context);
    });
  }

  // ── Drawing ───────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    Theme.of(context);
    final group = _details?.group;
    final gutter = GoYoLayout.sideGutterOf(context, edge: 0);
    return PopScope(
      canPop: _closed || !_outbox.any((o) => o.failed),
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _confirmLeavingUnsent();
      },
      child: Scaffold(
        backgroundColor: GoYo.ground,
        appBar: AppBar(
          backgroundColor: GoYo.ground,
          surfaceTintColor: Colors.transparent,
          scrolledUnderElevation: 0,
          elevation: 0,
          leadingWidth: 60,
          leading: Padding(
            padding: const EdgeInsets.only(left: GoYoSpace.lg),
            child: Center(
                child: SoftIconButton.back(
                    onPressed: () => Navigator.maybePop(context))),
          ),
          titleSpacing: GoYoSpace.md,
          title: _kept != null
              ? _keptTitle(_kept!)
              : group == null
                  ? null
                  : _title(group),
        ),
        body: Padding(
          padding: EdgeInsets.symmetric(horizontal: gutter),
          child: Column(
            children: [
              Expanded(child: _body()),
              if (_kept != null)
                _overLine(_kept!)
              else if (_loaded && !_locked && _failure == null) ...[
                if (_replyingTo != null || _editing != null) _aboveComposer(),
                _composer(),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// Leads nowhere: who is in it, and all else about it, is not theirs to see.
  Widget _keptTitle(KeptGroup kept) =>
      _titleRow(null, kept.name, kept.how, trailing: const []);

  Widget _title(GroupSummary group) => SoftPressable(
        semanticLabel: '${group.name}, ${peopleLine(group.people)}. '
            'Open the group details',
        scale: false,
        onTap: () async {
          final gone = await Navigator.push<bool>(
              context,
              MaterialPageRoute(
                  builder: (_) => GroupDetailsPage(
                      ref: widget.ref, onLeaving: _onLeaving)));
          if (!mounted) return;
          if (gone == true) {
            closePage(context);
          } else {
            _reload();
          }
        },
        builder: (context, s) => AnimatedOpacity(
          duration: GoYoMotion.press,
          opacity: s.pressed ? 0.6 : 1,
          child: _titleRow(
            group.photoUrl,
            group.name,
            peopleLine(group.people),
            trailing: [
              Icon(Icons.chevron_right_rounded,
                  size: GoYoIconSize.regular, color: GoYo.textMuted),
              const SizedBox(width: GoYoSpace.md),
            ],
          ),
        ),
      );

  Widget _titleRow(String? photoUrl, String name, String line,
          {required List<Widget> trailing}) =>
      Row(
        children: [
          GroupAvatar(photoUrl: photoUrl, radius: 18),
          const SizedBox(width: GoYoSpace.sm + 2),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GoYoType.heading),
                Text(line, maxLines: 1, style: GoYoType.caption),
              ],
            ),
          ),
          ...trailing,
        ],
      );

  /// Where the text bar was. Also over a locked chat: what it says is no
  /// secret, and it can be deleted without being read.
  Widget _overLine(KeptGroup kept) => SafeArea(
        top: false,
        child: ConstrainedBox(
          // With large text it scrolls, and leaves the chat its room.
          constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * 0.4),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: Column(children: [
              Text(
                '${kept.removed ? 'You were removed from' : 'You left'} this '
                'group. You can read the chat up to then.',
                textAlign: TextAlign.center,
                style: GoYoType.subtle,
              ),
              SoftButton.tertiary(
                label: 'Delete chat',
                icon: Icons.delete_outline_rounded,
                compact: true,
                danger: true,
                onPressed: () => _deleteKept(kept),
              ),
            ]),
          ),
        ),
      );

  Widget _body() {
    if (!_loaded) {
      return Center(child: CircularProgressIndicator(color: GoYo.accent));
    }
    if (_locked) {
      return Center(
        child: SingleChildScrollView(
          child: SoftEmptyState(
            icon: Icons.lock_rounded,
            tone: SoftTone.accent,
            title: 'Messages are locked',
            message: 'Verify it is you to read this conversation.',
            action: SoftButton.primary(
              label: 'Unlock',
              icon: Icons.lock_open_rounded,
              onPressed: _unlock,
            ),
          ),
        ),
      );
    }
    if (_failure != null) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(GoYoSpace.xl),
          child: SoftNotice.error(
            title: "Couldn't load this chat",
            message: _failure!,
            action: SoftButton.secondary(
                label: 'Try again', compact: true, onPressed: _reload),
          ),
        ),
      );
    }
    final ids = _messages.keys.toList()..sort();
    final shown = ids.length;
    return ListView.builder(
      controller: _scroll,
      reverse: true,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      // The last is above the oldest: what says that there is more.
      itemCount: _outbox.length + shown + 1,
      itemBuilder: (_, i) {
        if (i < _outbox.length) return _unsent(_outbox[_outbox.length - 1 - i]);
        final at = shown - 1 - (i - _outbox.length);
        if (at < 0) return _aboveOldest();
        return _line(_messages[ids[at]]!,
            before: at > 0 ? _messages[ids[at - 1]] : null);
      },
    );
  }

  Widget _aboveOldest() {
    if (_olderFailed) {
      return Center(
        child: SoftButton.tertiary(
            label: "Couldn't load older messages. Try again",
            compact: true,
            onPressed: _loadOlder),
      );
    }
    if (_loadingOlder) {
      return Padding(
        padding: const EdgeInsets.all(GoYoSpace.md),
        child: Center(
          child: SizedBox.square(
            dimension: 20,
            child: CircularProgressIndicator(
                strokeWidth: 2.2, color: GoYo.accent),
          ),
        ),
      );
    }
    return const SizedBox.shrink();
  }

  Widget _line(GroupMessage m, {GroupMessage? before}) {
    final day = ServerTime.day(m.createdAt);
    final newDay = day.isNotEmpty && day != ServerTime.day(before?.createdAt);
    final Widget line;
    if (m.system) {
      line = ChatLine(groupEventLine(m.text, name: m.subject?.name, you: m.mine));
    } else if (m.hidden) {
      line = const ChatLine(groupHiddenLine);
    } else {
      final starts = newDay ||
          before == null ||
          before.system ||
          before.hidden ||
          before.mine ||
          before.sender?.id != m.sender?.id;
      line = MessageBubble(
        message: {
          'id': m.id,
          'mine': m.mine,
          'text': _said(m),
          'deleted': m.deleted,
          'edited': m.editedAt != null,
          'likes': m.likes,
          'liked_by_me': m.liked == true,
          'created_at': m.createdAt,
          'reply_to': _quote(m.replyToId),
        },
        matchId: 0, // voice notes only, of which a group has none
        author: m.mine
            ? null
            : MessageAuthor(
                name: m.sender?.name ?? 'Former member',
                photoUrl: m.sender?.photoUrl,
                starts: starts),
        trip: m.trip,
        onOpenTrip: () => _openTrip(m),
        onReply: _kept != null ? null : () => _reply(m),
        onLike: _kept != null ? null : () => _toggleLike(m),
        onMenu: (rect, lifted) => _actions(m, rect, lifted),
      );
    }
    return Column(
      key: ValueKey(m.id),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [if (newDay) ChatLine(day), line],
    );
  }

  Map<String, Object?>? _quote(int? id) {
    final quoted = _messages[id] ?? _quoted[id];
    if (quoted == null) return null;
    return {
      'mine': quoted.mine,
      'name': quoted.hidden ? 'Blocked' : quoted.sender?.name ?? 'Former member',
      'text': _said(quoted),
    };
  }

  Widget _unsent(_Outgoing item) => Column(
        key: ValueKey(item.clientId),
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          MessageBubble(
            message: {
              'mine': true,
              'text': item.words,
              'reply_to': _quote(item.replyTo?.id),
            },
            matchId: 0,
            onReply: () {},
            onLike: () {},
            onMenu: (rect, lifted) {
              if (item.failed) _unsentActions(item, rect, lifted);
            },
          ),
          if (item.failed)
            SoftButton.tertiary(
              label: 'Not sent. Tap to retry',
              icon: Icons.error_outline_rounded,
              compact: true,
              danger: true,
              onPressed: () => _retry(item),
            )
          else
            Text('Sending…', style: GoYoType.caption),
        ],
      );

  /// What is being answered or edited, so that it stays in sight.
  Widget _aboveComposer() {
    final editing = _editing;
    final m = editing ?? _replyingTo!;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 8, 0),
      child: Container(
        padding: const EdgeInsets.fromLTRB(10, 7, 4, 7),
        decoration: BoxDecoration(
          color: GoYo.surfaceInset,
          borderRadius: BorderRadius.circular(GoYoRadius.chip),
          border: Border(left: BorderSide(color: GoYo.verdigris, width: 3)),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    editing != null
                        ? 'Editing your message'
                        : m.mine
                            ? 'Replying to yourself'
                            : 'Replying to ${m.sender?.name ?? 'a former member'}',
                    style: GoYoType.caption.copyWith(
                        fontWeight: FontWeight.w700, color: GoYo.accent),
                  ),
                  const SizedBox(height: 2),
                  Text(_said(m),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoYoType.caption),
                ],
              ),
            ),
            IconButton(
              tooltip: editing != null ? 'Cancel editing' : 'Cancel reply',
              icon: Icon(Icons.close_rounded,
                  size: GoYoIconSize.regular, color: GoYo.textMuted),
              onPressed: _saving
                  ? null
                  : editing != null
                      ? _endEdit
                      : () => setState(() => _replyingTo = null),
            ),
          ],
        ),
      ),
    );
  }

  Widget _composer() => SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
          child: Row(
            children: [
              if (_editing == null) ...[
                SoftIconButton(
                  key: _addKey,
                  icon: Icons.add_rounded,
                  tooltip: 'Share a saved trip',
                  circle: true,
                  onPressed: _shareSaved,
                ),
                const SizedBox(width: 8),
              ],
              Expanded(
                child: TextField(
                  controller: _input,
                  focusNode: _focus,
                  style: GoYoType.body,
                  minLines: 1,
                  maxLines: 4,
                  textCapitalization: TextCapitalization.sentences,
                  // The server's own limit (_GROUP_WORDS_MAX). The count shows
                  // as they come near it.
                  maxLength: 2000,
                  buildCounter: (context,
                          {required currentLength,
                          required isFocused,
                          required maxLength}) =>
                      currentLength > 1800
                          ? Text('$currentLength / $maxLength',
                              style: GoYoType.caption)
                          : null,
                  cursorColor: GoYo.accent,
                  decoration: softInputDecoration(
                    hint: 'Message…',
                    radius: GoYoRadius.card,
                    contentPadding: const EdgeInsets.symmetric(
                        horizontal: 16, vertical: 12),
                  ),
                  onSubmitted: (_) => _send(),
                ),
              ),
              const SizedBox(width: 8),
              ValueListenableBuilder(
                valueListenable: _input,
                builder: (context, value, _) => SoftIconButton(
                  icon: _editing != null
                      ? Icons.check_rounded
                      : Icons.send_rounded,
                  tooltip: _editing != null ? 'Save' : 'Send',
                  filled: true,
                  circle: true,
                  busy: _saving,
                  onPressed: value.text.trim().isEmpty ? null : _send,
                ),
              ),
            ],
          ),
        ),
      );
}
