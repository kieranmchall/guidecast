import 'library_domain.dart';

enum HomeShelf {
  unfinished('HM1'),
  channels('HM2'),
  movies('HM3'),
  series('HM4'),
  newMovies('HM5'),
  newSeries('HM6');

  const HomeShelf(this.readCode);
  final String readCode;
}

typedef HomeCard = ({
  FavouriteId item,
  String title,
  String? rating,
  String? format,
  String? episode,
  String? episodeTitle,
  Duration? position,
});

final class HomeFailure implements Exception {
  const HomeFailure(this.shelf, this.cause);
  final HomeShelf shelf;
  final HistoryCause cause;
  String get code => '${shelf.readCode}${cause.suffix}';
}

abstract interface class HomeRepository {
  Stream<void> get changes;
  List<HomeCard> read(HomeShelf shelf, int limit, {int offset = 0});
}
