/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';
import 'dart:io';

import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';
import 'package:go_router/go_router.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:provider/provider.dart';
import 'package:sheetopia/data/repositories/scores/score.dart';
import 'package:sheetopia/data/repositories/scores/scores_repository.dart';
import 'package:sheetopia/data/repositories/scores/stroke.dart';
import 'package:sheetopia/data/services/database/scores_table.dart';
import 'package:sheetopia/ui/annotate/annotation_painter.dart';
import 'package:sheetopia/ui/common/toast.dart';
import 'package:sheetopia/ui/edit_score/edit_score_viewmodel.dart';
import 'package:sheetopia/ui/score/missing_file_view.dart';
import 'package:sheetopia/ui/score/unsupported_file_view.dart';

class EditScorePreview extends StatefulWidget {
  final Score score;

  const EditScorePreview({super.key, required this.score});

  @override
  State<EditScorePreview> createState() => _EditScorePreviewState();
}

class _EditScorePreviewState extends State<EditScorePreview> {
  PdfDocumentRefFile? pdfRef;
  int _pdfRefGeneration = 0;
  bool _documentReleased = false;

  late final ScoresRepository _scoresRepo;
  final Map<int, List<Stroke>> _annotations = {};
  StreamSubscription? _annotationsSub;

  PdfDocumentRefFile _createPdfRef() => PdfDocumentRefFile(
    widget.score.file!.path,
    autoDispose: true,
    key: PdfDocumentRefKey("${widget.score.file!.path}-$_pdfRefGeneration"),
  );

  @override
  void initState() {
    super.initState();
    if (widget.score.file != null && widget.score.fileType == FileType.pdf) {
      pdfRef = _createPdfRef();
    }
    _scoresRepo = context.read<ScoresRepository>();
    _loadAnnotations();
    _annotationsSub = _scoresRepo.updatedScoreIds
        .where((s) => s.any((id) => id == widget.score.id))
        .listen((_) => _loadAnnotations());
  }

  // Windows can't replace a file that PDFium holds open.
  Future<void> _releaseDocument() async {
    final ref = pdfRef;
    if (ref == null ||
        _documentReleased ||
        widget.score.file == null ||
        widget.score.fileType != FileType.pdf) {
      return;
    }
    final listenable = ref.resolveListenable();
    await listenable.load();
    final document = listenable.document;
    if (!mounted) return;
    setState(() => _documentReleased = true);
    await WidgetsBinding.instance.endOfFrame;
    await document?.dispose();
  }

  void _reopenDocument() {
    if (!mounted || !_documentReleased) return;
    setState(() {
      _documentReleased = false;
      _pdfRefGeneration++;
      pdfRef = _createPdfRef();
    });
  }

  Future<void> _changeFile(EditScoreViewModel viewModel) async {
    try {
      await viewModel.changeFile(
        beforeReplace: Platform.isWindows ? _releaseDocument : null,
      );
    } on ScoreFileException catch (e, st) {
      _reopenDocument();
      Toast.exception(e, st: st, errorMsg: e.userMessage);
    } catch (e, st) {
      _reopenDocument();
      Toast.exception(e, st: st, errorMsg: "Failed to change score file!");
    }
  }

  Future<void> _loadAnnotations() async {
    final pages = await _scoresRepo.getAnnotations(widget.score.id);
    if (!mounted) return;
    setState(() {
      _annotations
        ..clear()
        ..addAll(pages);
    });
  }

  void _paintPage(Canvas canvas, Rect pageRect, PdfPage page) {
    final strokes = _annotations[page.pageNumber - 1];
    if (strokes == null || strokes.isEmpty) return;
    canvas.save();
    canvas.translate(pageRect.left, pageRect.top);
    AnnotationPainter(strokes: strokes).paint(canvas, pageRect.size);
    canvas.restore();
  }

  @override
  void didUpdateWidget(covariant EditScorePreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.score.fileReference != widget.score.fileReference) {
      _documentReleased = false;
    }
    if (widget.score.file != null &&
        widget.score.fileType == FileType.pdf &&
        (oldWidget.score.fileReference != widget.score.fileReference ||
            oldWidget.score.file == null && widget.score.file != null)) {
      pdfRef = _createPdfRef();
    }
    if (oldWidget.score.id != widget.score.id) {
      _annotationsSub?.cancel();
      _annotationsSub = _scoresRepo.updatedScoreIds
          .where((s) => s.any((id) => id == widget.score.id))
          .listen((_) => _loadAnnotations());
      _loadAnnotations();
    }
  }

  @override
  void dispose() {
    _annotationsSub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_documentReleased) {
      return const Center(child: CircularProgressIndicator.adaptive());
    }
    return Stack(
      children: [
        if (widget.score.file == null)
          MissingFileView(score: widget.score)
        else
          switch (widget.score.fileType) {
            FileType.pdf => PdfViewer(
              pdfRef!,
              params: PdfViewerParams(
                interactionDelegateProvider:
                    const PdfViewerScrollInteractionDelegateProviderPhysics(),
                scrollPhysics: const ClampingScrollPhysics(),
                scrollByMouseWheel: 1,
                scaleByPointerScale: 0.8,
                pagePaintCallbacks: [_paintPage],
              ),
            ),
            _ => UnsupportedFileView(fileType: widget.score.fileType),
          },
        Consumer<EditScoreViewModel>(
          builder: (context, viewModel, _) {
            if (viewModel.isImport || widget.score.file == null) {
              return const SizedBox.shrink();
            }
            return Align(
              alignment: Alignment.topRight,
              child: Builder(
                builder: (context) {
                  Future<void> save() async {
                    if (!await viewModel.save()) return;
                    if (!context.mounted) return;
                    Toast.show("Successfully saved score file!");
                  }

                  Future<void> share() async {
                    Rect? sharePositionOrigin;
                    if (Platform.isIOS) {
                      final box = context.findRenderObject() as RenderBox?;
                      if (box != null) {
                        sharePositionOrigin =
                            box.localToGlobal(Offset.zero) & box.size;
                      }
                    }
                    await viewModel.share(
                      sharePositionOrigin: sharePositionOrigin,
                    );
                  }

                  return Platform.isIOS
                      ? IconButton(
                          onPressed: () {
                            share();
                          },
                          color: Colors.white,
                          iconSize: 20,
                          padding: const EdgeInsets.all(8),
                          style: ButtonStyle(
                            backgroundColor: WidgetStateProperty.all(
                              Colors.black.withAlpha(100),
                            ),
                          ),
                          icon: const Icon(Symbols.ios_share),
                        )
                      : Platform.isAndroid
                      ? MenuAnchor(
                          builder: (context, controller, child) =>
                              IconButton.filled(
                                color: Colors.white,
                                iconSize: 20,
                                padding: const EdgeInsets.all(8),
                                style: ButtonStyle(
                                  backgroundColor: WidgetStateProperty.all(
                                    Colors.black.withAlpha(100),
                                  ),
                                ),
                                onPressed: () {
                                  if (controller.isOpen) {
                                    controller.close();
                                  } else {
                                    controller.open();
                                  }
                                },
                                icon: const Icon(Symbols.share),
                              ),
                          menuChildren: [
                            MenuItemButton(
                              onPressed: () {
                                share();
                              },
                              trailingIcon: const Icon(Symbols.share),
                              child: const Text("Share"),
                            ),
                            MenuItemButton(
                              onPressed: () {
                                save();
                              },
                              trailingIcon: const Icon(Symbols.save_alt),
                              child: const Text("Export"),
                            ),
                          ],
                        )
                      : IconButton(
                          onPressed: () {
                            save();
                          },
                          icon: const Icon(Symbols.save_alt),
                          color: Colors.white,
                          iconSize: 20,
                          padding: const EdgeInsets.all(8),
                          style: ButtonStyle(
                            backgroundColor: WidgetStateProperty.all(
                              Colors.black.withAlpha(100),
                            ),
                          ),
                        );
                },
              ),
            );
          },
        ),
        Consumer<EditScoreViewModel>(
          builder: (context, viewModel, _) {
            if (viewModel.isImport) return const SizedBox.shrink();
            return Align(
              alignment: Alignment.bottomRight,
              child: Padding(
                padding: const EdgeInsets.all(8.0),
                child: FilledButton.icon(
                  onPressed: () => _changeFile(viewModel),
                  icon: const Icon(Symbols.swap_horiz),
                  label: const Text("Change"),
                ),
              ),
            );
          },
        ),
        Consumer<EditScoreViewModel>(
          builder: (context, viewModel, _) {
            if (viewModel.isImport ||
                widget.score.file == null ||
                widget.score.fileType != FileType.pdf) {
              return const SizedBox.shrink();
            }
            return Align(
              alignment: Alignment.bottomLeft,
              child: Padding(
                padding: const EdgeInsets.all(8.0),
                child: FilledButton.icon(
                  onPressed: () =>
                      context.go('/scores/${widget.score.id}/edit/annotate'),
                  icon: const Icon(Symbols.draw),
                  label: const Text("Annotate"),
                ),
              ),
            );
          },
        ),
      ],
    );
  }
}
