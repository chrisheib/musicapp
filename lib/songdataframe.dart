import 'dart:async';
import 'package:audio_session/audio_session.dart';
import 'package:audio_video_progress_bar/audio_video_progress_bar.dart';
import 'package:flutter/material.dart';
import 'package:fluttertoast/fluttertoast.dart';
import 'package:get_it/get_it.dart';
import 'package:just_audio/just_audio.dart';
import 'package:musicapp/audio_dynamics.dart';
import 'package:musicapp/audio_handler.dart';
import 'package:musicapp/database.dart';
import 'package:musicapp/main.dart';
import 'package:musicapp/number_prompt.dart';
import 'package:musicapp/path.dart';
import 'package:mutex/mutex.dart';
import 'package:text_scroll/text_scroll.dart';
import 'song.dart';

String printDuration(Duration duration) {
  String twoDigits(int n) => n.toString().padLeft(2, "0");
  // String twoDigitMinutes = twoDigits(duration.inMinutes.remainder(60));
  String twoDigitSeconds = twoDigits(duration.inSeconds.remainder(60));
  return "${twoDigits(duration.inMinutes)}:$twoDigitSeconds";
}

class SongDataFrame extends StatefulWidget {
  final AudioPlayer player;

  final dynamic compact;

  const SongDataFrame(
      {required Key key, required this.player, required this.compact})
      : super(key: key);

  @override
  State<StatefulWidget> createState() => _SongDataFrameState();
}

class _SongDataFrameState extends State<SongDataFrame> {
  late Song song;
  bool playing = false;
  bool loading = false;
  bool paused = false;
  bool pausedByInterruption = false;
  double? ratingScale;
  double volume = .85;
  final AudioDynamicsController dynamics = GetIt.I<AudioDynamicsController>();
  DateTime lastSongChange = DateTime.now();
  final m = Mutex();
  late final Timer periodicUpdateTimer;
  StreamSubscription<AudioInterruptionEvent>? interruptionSubscription;

  _SongDataFrameState() {
    song = Song(
        id: 0,
        title: "",
        album: "",
        artist: "",
        length: "",
        filename: "",
        rating: 0,
        downloaded: 0);
    periodicUpdateTimer =
        Timer.periodic(const Duration(milliseconds: 150), (Timer t) async {
      // logger.info(
      // "playing: ${playing}, pos: ${widget.player.position}, dur: ${widget.player.duration}");
      await m.protect(() async {
        // init rating scale. Must be async :/
        ratingScale ??= await getConfigDouble("rating_scale") ?? 2;

        // play next song if skipped in notification
        if (getConfig().skip) {
          getConfig().skip = false;
          logger.info("Skipped in notification, playing next one.");
          await play(protected: false);
        }

        // pause if paused in notification
        if (getConfig().pause) {
          getConfig().pause = false;
          logger.info("Paused in Notification, pausing.");
          pauseUnpause();
        }

        // continue if play in notification
        if (getConfig().play) {
          getConfig().play = false;
          logger.info("Play in Notification, calling pause again.");
          pauseUnpause();
        }

        // upvote if upvote in notification
        if (getConfig().upvote) {
          getConfig().upvote = false;
          logger.info("upvote in notification, upvoting.");
          upvote();
        }

        // downvote if downvote in notification
        if (getConfig().downvote) {
          getConfig().downvote = false;
          logger.info("downvote in notification, skipping.");
          downvoteskip();
        }

        // play next song if current one is over
        if (playing &&
            widget.player.position >=
                (widget.player.duration ?? const Duration(days: 1 << 63))) {
          if (playing) {
            if (DateTime.now().difference(lastSongChange) >
                const Duration(seconds: 1)) {
              logger.info("End of song, playing next one.");
              await play(protected: false);
            }
          }
        }
      });

      setState(() {});
    });

    initAudioInterruptionHandling();
  }

  void initAudioInterruptionHandling() async {
    final session = await AudioSession.instance;
    interruptionSubscription =
        session.interruptionEventStream.listen((event) async {
      if (!event.begin) {
        if (pausedByInterruption) {
          logger.info("Audio interruption ended, resuming playback.");
          pausedByInterruption = false;
          await widget.player.play();
          paused = false;
          setState(() {});
        }
        return;
      }

      // Pause fully for announcement interruptions instead of ducking.
      if (event.type == AudioInterruptionType.duck ||
          event.type == AudioInterruptionType.pause) {
        if (playing && !paused && !loading) {
          logger.info(
              "Audio interruption started (${event.type}), pausing playback.");
          pausedByInterruption = true;
          await widget.player.pause();
          paused = true;
          setState(() {});
        }
      }
    });
  }

  @override
  void dispose() {
    periodicUpdateTimer.cancel();
    interruptionSubscription?.cancel();
    super.dispose();
  }

  Future<void> play({int id = -1, bool protected = true}) async {
    if (protected) {
      await m.acquire();
      logger.info("acquire lock");
    }

    try {
      await widget.player.seek(const Duration());
      await widget.player.stop();
      // await widget.player.setAudioSource(AudioSource.);
      do {
        if (id == -1) {
          var db = await getDbConnection();
          song = await Song.fetchRandom(db, scale: ratingScale);
        } else {
          song = await Song.fetch(id);
        }
        loading = true;
        setState(() {});

        if (song.downloaded != 1) {
          logger.info("Song not downloaded, first try.");
          await song.download();
        }

        if (song.downloaded != 1) {
          logger.info("Song not downloaded, retry.");
        }
      } while (song.downloaded != 1);
      var path = await getSongDir(song.id);
      logger.info("Setting source: $path");

      getConfig().mediaItem = song.toMediaItem();

      await widget.player.setAudioSource(
          AudioSource.uri(
            Uri.file(path),
            tag: song.toMediaItem(),
          ),
          initialPosition: null,
          initialIndex: null,
          preload: true);

      // getConfig().mediaItem = song.toMediaItem();

      widget.player.play(); // Play without waiting for completion

      loading = false;
      playing = true;
      paused = false;
      lastSongChange = DateTime.now();
    } finally {
      if (protected) {
        m.release();
        logger.info("release lock");
      }
    }
  }

  void pauseUnpause() async {
    if (loading) {
      return;
    }
    if (!playing) {
      play();
      return;
    }
    if (paused) {
      widget.player.play();
      paused = false;
    } else {
      await widget.player.pause();
      paused = true;
    }
  }

  void downvoteskip() async {
    if (await song.downvote()) {
      Fluttertoast.showToast(
          msg: "Song downgevotet ⬇️",
          toastLength: Toast.LENGTH_SHORT,
          gravity: ToastGravity.SNACKBAR,
          timeInSecForIosWeb: 1,
          backgroundColor: Colors.green,
          textColor: Colors.black,
          fontSize: 16.0);
      setNotificationRating(song.rating);
    }
    await play();
  }

  void upvote() async {
    if (!song.upvoted) {
      var success = await song.upvote();
      if (success) {
        Fluttertoast.showToast(
            msg: "Song upgevotet ❤️",
            toastLength: Toast.LENGTH_SHORT,
            gravity: ToastGravity.SNACKBAR,
            timeInSecForIosWeb: 1,
            backgroundColor: Colors.green,
            textColor: Colors.black,
            fontSize: 16.0);
        setNotificationRating(song.rating);
      }
    } else {
      var success = await song.downvote();
      if (success) {
        Fluttertoast.showToast(
            msg: "Upvote entfernt 💔",
            toastLength: Toast.LENGTH_SHORT,
            gravity: ToastGravity.SNACKBAR,
            timeInSecForIosWeb: 1,
            backgroundColor: Colors.green,
            textColor: Colors.black,
            fontSize: 16.0);
        setNotificationRating(song.rating);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    String title = song.title != "" ? song.title.trim() : song.filename.trim();
    String artist = song.artist != "" ? " │ ${song.artist.trim()}" : "";
    String album = song.album != "" ? " │ ${song.album.trim()}" : "";
    String rating = "${song.rating} ⭐ │ ";
    // String rating = "${song.rating} ⭐┃ ┃ ┃ │┃┃  ";
    String text = " $rating$title$artist$album";
    if (widget.compact) {
      return Center(
        child: Column(children: [
          TextScroll(
            text,
            style: const TextStyle(fontSize: 26),
            pauseBetween: const Duration(milliseconds: 2500),
            intervalSpaces: 15,
            velocity: Velocity(pixelsPerSecond: Offset(120, 0)),
          ),
          Container(
              margin: const EdgeInsets.symmetric(horizontal: 15, vertical: 8),
              child: ProgressBar(
                progress: widget.player.position,
                total: loading
                    ? const Duration()
                    : widget.player.duration ?? const Duration(),
                onSeek: (duration) {
                  logger.info('User selected a new time: $duration');
                  widget.player.seek(duration);
                },
                timeLabelTextStyle: const TextStyle(fontSize: 22),
              )),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                  margin: const EdgeInsets.all(3.0),
                  child: MaterialButton(
                    height: 90,
                    minWidth: 90,
                    onPressed: pauseUnpause,
                    color: Colors.blueAccent.shade100,
                    child: Text(getPlayButtonText(),
                        style: const TextStyle(fontSize: 40)),
                  )),
              Container(
                  margin: const EdgeInsets.all(3.0),
                  child: MaterialButton(
                    height: 90,
                    minWidth: 90,
                    onPressed: play,
                    color: Colors.blueAccent.shade100,
                    child: Text(getSkipButtonText(),
                        style: const TextStyle(fontSize: 40)),
                  )),
              Container(
                  margin: const EdgeInsets.all(3.0),
                  child: MaterialButton(
                    height: 90,
                    minWidth: 90,
                    onPressed: upvote,
                    color: song.upvoted
                        ? Colors.greenAccent.shade200
                        : Colors.blueAccent.shade100,
                    child: const Text("💓", style: TextStyle(fontSize: 40)),
                  )),
              Container(
                  margin: const EdgeInsets.all(3.0),
                  child: MaterialButton(
                    height: 90,
                    minWidth: 90,
                    onPressed: downvoteskip,
                    color: Colors.blueAccent.shade100,
                    child: const Text("🤮", style: TextStyle(fontSize: 40)),
                  )),
            ],
          ),
        ]),
      );
    } else {
      return Center(
        child: Column(
          children: [
            TextScroll(
              song.title != "" ? song.title : song.filename,
              style: const TextStyle(fontSize: 30),
              pauseBetween: const Duration(milliseconds: 2500),
              intervalSpaces: 15,
            ),
            TextScroll(
              song.album,
              style: const TextStyle(fontSize: 30),
              pauseBetween: const Duration(milliseconds: 2500),
              intervalSpaces: 15,
            ),
            TextScroll(
              song.artist,
              style: const TextStyle(fontSize: 30),
              pauseBetween: const Duration(milliseconds: 2500),
              intervalSpaces: 15,
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(song.rating >= 1 ? "★" : "☆",
                    style: const TextStyle(fontSize: 40)),
                Text(song.rating >= 2 ? "★" : "☆",
                    style: const TextStyle(fontSize: 40)),
                Text(song.rating >= 3 ? "★" : "☆",
                    style: const TextStyle(fontSize: 40)),
                Text(song.rating >= 4 ? "★" : "☆",
                    style: const TextStyle(fontSize: 40)),
                Text(song.rating >= 5 ? "★" : "☆",
                    style: const TextStyle(fontSize: 40)),
                Text(song.rating >= 6 ? "★" : "☆",
                    style: const TextStyle(fontSize: 40)),
                Text(song.rating >= 7 ? "★" : "☆",
                    style: const TextStyle(fontSize: 40)),
              ],
            ),
            Container(
                margin: const EdgeInsets.symmetric(horizontal: 15, vertical: 8),
                child: ProgressBar(
                  progress: widget.player.position,
                  total: loading
                      ? const Duration()
                      : widget.player.duration ?? const Duration(),
                  onSeek: (duration) {
                    logger.info('User selected a new time: $duration');
                    widget.player.seek(duration);
                  },
                  timeLabelTextStyle: const TextStyle(fontSize: 26),
                )),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Container(
                    margin: const EdgeInsets.all(5.0),
                    child: MaterialButton(
                      height: 80,
                      minWidth: 150,
                      onPressed: pauseUnpause,
                      color: Colors.blueAccent.shade100,
                      child: Text(getPlayButtonText(),
                          style: const TextStyle(fontSize: 40)),
                    )),
                Container(
                    margin: const EdgeInsets.all(5.0),
                    child: MaterialButton(
                      height: 80,
                      minWidth: 150,
                      onPressed: play,
                      color: Colors.blueAccent.shade100,
                      child: Text(getSkipButtonText(),
                          style: const TextStyle(fontSize: 40)),
                    )),
              ],
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Container(
                    margin: const EdgeInsets.all(5.0),
                    child: MaterialButton(
                      height: 80,
                      minWidth: 150,
                      onPressed: upvote,
                      color: song.upvoted
                          ? Colors.greenAccent.shade200
                          : Colors.blueAccent.shade100,
                      child: const Text("💓", style: TextStyle(fontSize: 40)),
                    )),
                Container(
                    margin: const EdgeInsets.all(5.0),
                    child: MaterialButton(
                      height: 80,
                      minWidth: 150,
                      onPressed: downvoteskip,
                      color: Colors.blueAccent.shade100,
                      child: const Text("🤮", style: TextStyle(fontSize: 40)),
                    )),
              ],
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text("Scale: ${(ratingScale ?? 3).toStringAsFixed(1)}",
                    style: const TextStyle(fontSize: 25)),
                Slider(
                  value: ratingScale ?? 3,
                  min: 0.5,
                  max: 4,
                  divisions: 35,
                  label: (ratingScale ?? 3).toStringAsFixed(1),
                  onChanged: (double value) {
                    setState(() {
                      ratingScale = value;
                      setConfigDouble("rating_scale", value);
                    });
                  },
                ),
              ],
            ),
            if (dynamics.initialized && dynamics.supported) ...[
              SwitchListTile(
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 40, vertical: 0),
                title: const Text("Dynamikkompressor",
                    style: TextStyle(fontSize: 25)),
                subtitle: const Text(
                    "Native Verarbeitung. \"Aus\" schaltet den Effekt vollständig ab."),
                value: dynamics.settings.enabled,
                onChanged: (enabled) async {
                  await dynamics
                      .update(dynamics.settings.copyWith(enabled: enabled));
                  if (mounted) setState(() {});
                },
              ),
              _dynamicsSlider(
                label:
                    "Schwellwert: ${dynamics.settings.thresholdDb.toStringAsFixed(0)} dB",
                value: dynamics.settings.thresholdDb,
                min: -40,
                max: -10,
                divisions: 30,
                onChanged: (value) {
                  setState(() {
                    dynamics.settings =
                        dynamics.settings.copyWith(thresholdDb: value);
                  });
                },
                onChangeEnd: (value) {
                  dynamics
                      .update(dynamics.settings.copyWith(thresholdDb: value));
                },
              ),
              _dynamicsSlider(
                label:
                    "Kompression: 1:${dynamics.settings.ratio.toStringAsFixed(1)}",
                value: dynamics.settings.ratio,
                min: 1.5,
                max: 8,
                divisions: 13,
                onChanged: (value) {
                  setState(() {
                    dynamics.settings =
                        dynamics.settings.copyWith(ratio: value);
                  });
                },
                onChangeEnd: (value) {
                  dynamics.update(dynamics.settings.copyWith(ratio: value));
                },
              ),
              _dynamicsSlider(
                label:
                    "Ausgangspegel: +${dynamics.settings.makeupGainDb.toStringAsFixed(1)} dB",
                value: dynamics.settings.makeupGainDb,
                min: 0,
                max: 18,
                divisions: 36,
                onChanged: (value) {
                  setState(() {
                    dynamics.settings =
                        dynamics.settings.copyWith(makeupGainDb: value);
                  });
                },
                onChangeEnd: (value) {
                  dynamics
                      .update(dynamics.settings.copyWith(makeupGainDb: value));
                },
              ),
              if (dynamics.error != null)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 40),
                  child: Text(
                    "Kompressor nicht verfügbar: ${dynamics.error}",
                    style: const TextStyle(color: Colors.redAccent),
                  ),
                ),
            ],
            if (dynamics.initialized && !dynamics.supported)
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 40, vertical: 8),
                child: Text(
                  "Dynamikkompressor benötigt Android 9 oder neuer.",
                ),
              ),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text("Volume: ${(volume).toStringAsFixed(2)}",
                    style: const TextStyle(fontSize: 25)),
                Slider(
                  value: volume,
                  min: 0,
                  max: 1,
                  divisions: 100,
                  label: (volume).toStringAsFixed(2),
                  onChanged: (double value) {
                    setState(() {
                      volume = value;
                      widget.player.setVolume(volume * volume);
                    });
                  },
                ),
              ],
            ),
            MaterialButton(
              color: Colors.blueAccent.shade100,
              onPressed: downloadNSongs,
              child: const Text("Download N songs"),
            ),
          ],
        ),
      );
    }
  }

  Widget _dynamicsSlider({
    required String label,
    required double value,
    required double min,
    required double max,
    required int divisions,
    required ValueChanged<double> onChanged,
    required ValueChanged<double> onChangeEnd,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 40),
      child: Column(
        children: [
          Text(label, style: const TextStyle(fontSize: 20)),
          Slider(
            value: value,
            min: min,
            max: max,
            divisions: divisions,
            label: label,
            onChanged: onChanged,
            onChangeEnd: onChangeEnd,
          ),
        ],
      ),
    );
  }

  void downloadNSongs() async {
    var db = await getDbConnection();
    if (!mounted) return;
    String numberString = await promptNumber(context) ?? "0";

    int? number = int.tryParse(numberString);
    if (number == null) {
      Fluttertoast.showToast(
          msg: "Du Tröte musst schon eine Nummer eingeben!",
          toastLength: Toast.LENGTH_SHORT,
          gravity: ToastGravity.SNACKBAR,
          timeInSecForIosWeb: 1,
          backgroundColor: Colors.red.shade300,
          textColor: Colors.black,
          fontSize: 16.0);
      throw Exception("Number expected, got $numberString");
    }
    if (number <= 0) {
      Fluttertoast.showToast(
          msg: "Bitte eine Zahl groesser als 0 eingeben.",
          toastLength: Toast.LENGTH_SHORT,
          gravity: ToastGravity.SNACKBAR,
          timeInSecForIosWeb: 1,
          backgroundColor: Colors.red.shade300,
          textColor: Colors.black,
          fontSize: 16.0);
      return;
    }

    final List<Map<String, dynamic>> maps =
        await db.query('songs', orderBy: "rating DESC", limit: number);
    var songs = maps.map((e) {
      return Song.fromJson(e);
    }).toList();

    if (songs.isEmpty) {
      Fluttertoast.showToast(
          msg: "Keine Songs zum Download gefunden.",
          toastLength: Toast.LENGTH_SHORT,
          gravity: ToastGravity.SNACKBAR,
          timeInSecForIosWeb: 1,
          backgroundColor: Colors.red.shade300,
          textColor: Colors.black,
          fontSize: 16.0);
      return;
    }

    final int total = songs.length;
    int completed = 0;
    int successful = 0;
    int nextMilestone = 10;

    Fluttertoast.showToast(
        msg: "Starte Batch-Download: $total Songs",
        toastLength: Toast.LENGTH_SHORT,
        gravity: ToastGravity.SNACKBAR,
        timeInSecForIosWeb: 1,
        backgroundColor: Colors.blue,
        textColor: Colors.black,
        fontSize: 16.0);

    for (Song s in songs) {
      logger.info(s);
      try {
        if (!await s.isDownloaded() && await s.download()) {
          successful += 1;
        }
      } catch (e) {
        logger.warning("Batch download failed for song ${s.id}: $e");
      }

      completed += 1;
      int percent = (completed * 100 ~/ total);
      while (percent >= nextMilestone && nextMilestone <= 100) {
        Fluttertoast.showToast(
            msg: "Batch-Download: $nextMilestone% ($completed/$total)",
            toastLength: Toast.LENGTH_SHORT,
            gravity: ToastGravity.SNACKBAR,
            timeInSecForIosWeb: 1,
            backgroundColor: Colors.blue,
            textColor: Colors.black,
            fontSize: 16.0);
        nextMilestone += 10;
      }
    }

    Fluttertoast.showToast(
        msg: "Batch fertig: $successful/$total Songs geladen",
        toastLength: Toast.LENGTH_LONG,
        gravity: ToastGravity.SNACKBAR,
        timeInSecForIosWeb: 1,
        backgroundColor: Colors.green.shade300,
        textColor: Colors.black,
        fontSize: 16.0);
  }

  String getSkipButtonText() {
    if (loading) {
      return '⏰';
    } else {
      return '⏭️';
    }
  }

  String getPlayButtonText() {
    if (loading) {
      return '⏰';
    } else if (playing && !paused) {
      return '⏸︎';
    } else {
      return '▶️';
    }
  }
}
