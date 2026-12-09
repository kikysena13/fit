import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/activity.dart';

class StorageService {
  static const MethodChannel _storageChannel =
      MethodChannel('personal_fitness_tracker/shared_storage');
  static const String _activitiesKey = 'ft_act_local';
  static const String _favoritesKey = 'ft_fav_local';
  static const String _savedMenusKey = 'ft_saved_menus_local';
  static bool _sharedFolderEnabled = false;

  Future<bool> initialize() async {
    final prefs = await SharedPreferences.getInstance();
    if (defaultTargetPlatform != TargetPlatform.android) {
      await _migrateLegacyData(prefs);
      await _removeLegacyAuthData(prefs);
      return true;
    }

    final hasFolder =
        await _storageChannel.invokeMethod<bool>('hasSelectedFolder') ?? false;
    if (!hasFolder) return false;

    _sharedFolderEnabled = true;
    try {
      await _restoreOrInitializeSharedFolder(prefs);
    } catch (_) {
      _sharedFolderEnabled = false;
      rethrow;
    }
    return true;
  }

  Future<bool> selectPersistentFolder() async {
    if (defaultTargetPlatform != TargetPlatform.android) {
      throw UnsupportedError(
          'Folder bersama hanya didukung pada perangkat Android.');
    }

    final selected =
        await _storageChannel.invokeMethod<bool>('pickFolder') ?? false;
    if (!selected) return false;

    final prefs = await SharedPreferences.getInstance();
    _sharedFolderEnabled = true;
    try {
      await _restoreOrInitializeSharedFolder(prefs);
    } catch (_) {
      _sharedFolderEnabled = false;
      rethrow;
    }
    return true;
  }

  Future<void> _restoreOrInitializeSharedFolder(SharedPreferences prefs) async {
    await _migrateLegacyData(prefs);
    final savedData = await _storageChannel.invokeMethod<String>('readData');
    if (savedData == null) {
      await _writeBackup(prefs);
    } else {
      await _restoreBackup(prefs, savedData);
    }
    await _removeLegacyAuthData(prefs);
  }

  Future<void> _migrateLegacyData(SharedPreferences prefs) async {
    final keys = prefs.getKeys();
    if (!keys.contains(_activitiesKey)) {
      final activities = <String, String>{};
      for (final key in keys.where((key) => key.startsWith('ft_act_'))) {
        for (final encoded in prefs.getStringList(key) ?? const <String>[]) {
          final activity = jsonDecode(encoded) as Map<String, dynamic>;
          final id = activity['id']?.toString();
          if (id != null && !RegExp(r'^hist_\d+_\d+$').hasMatch(id)) {
            activities.putIfAbsent(id, () => jsonEncode(activity));
          }
        }
      }
      await prefs.setStringList(_activitiesKey, activities.values.toList());
    }

    if (!keys.contains(_favoritesKey)) {
      final favorites = <String>{};
      for (final key in keys.where((key) => key.startsWith('ft_fav_'))) {
        favorites.addAll(prefs.getStringList(key) ?? const <String>[]);
      }
      if (favorites.isNotEmpty) {
        await prefs.setStringList(_favoritesKey, favorites.toList());
      }
    }

    if (!keys.contains(_savedMenusKey)) {
      final menus = <String, String>{};
      for (final key
          in keys.where((key) => key.startsWith('ft_saved_menus_'))) {
        for (final encoded in prefs.getStringList(key) ?? const <String>[]) {
          final menu = jsonDecode(encoded) as Map<String, dynamic>;
          final id = menu['id']?.toString();
          if (id != null) menus.putIfAbsent(id, () => jsonEncode(menu));
        }
      }
      await prefs.setStringList(_savedMenusKey, menus.values.toList());
    }
  }

  Future<void> _removeLegacyAuthData(SharedPreferences prefs) async {
    for (final key in prefs.getKeys().toList()) {
      if (key == 'ft_registered_accounts' ||
          key == 'ft_active_username' ||
          key == 'ft_active_fullname' ||
          (key.startsWith('ft_act_') && key != _activitiesKey) ||
          (key.startsWith('ft_fav_') && key != _favoritesKey) ||
          (key.startsWith('ft_saved_menus_') && key != _savedMenusKey)) {
        await prefs.remove(key);
      }
    }
  }

  Future<void> _writeBackup(SharedPreferences prefs) async {
    final activities = (prefs.getStringList(_activitiesKey) ?? const <String>[])
        .map((item) => jsonDecode(item))
        .toList();
    final menus = (prefs.getStringList(_savedMenusKey) ?? const <String>[])
        .map((item) => jsonDecode(item))
        .toList();
    final backup = jsonEncode({
      'version': 1,
      'activities': activities,
      'favoriteFoods': prefs.getStringList(_favoritesKey) ?? <String>[],
      'savedMenus': menus,
    });
    await _storageChannel.invokeMethod<void>('writeData', backup);
  }

  Future<void> _restoreBackup(SharedPreferences prefs, String savedData) async {
    final decoded = jsonDecode(savedData);
    if (decoded is! Map<String, dynamic> || decoded['version'] != 1) {
      throw const FormatException('Format berkas penyimpanan tidak dikenal.');
    }

    final rawActivities = decoded['activities'];
    final rawFavorites = decoded['favoriteFoods'];
    final rawMenus = decoded['savedMenus'];
    if (rawActivities is! List ||
        rawFavorites is! List ||
        rawMenus is! List ||
        rawActivities.any((item) => item is! Map) ||
        rawFavorites.any((item) => item is! String) ||
        rawMenus.any((item) => item is! Map)) {
      throw const FormatException('Isi berkas penyimpanan tidak valid.');
    }

    await prefs.setStringList(
      _activitiesKey,
      rawActivities.map((item) => jsonEncode(item)).toList(),
    );
    await prefs.setStringList(_favoritesKey, rawFavorites.cast<String>());
    await prefs.setStringList(
      _savedMenusKey,
      rawMenus.map((item) => jsonEncode(item)).toList(),
    );
  }

  Future<void> _persistIfEnabled() async {
    if (_sharedFolderEnabled) {
      await _writeBackup(await SharedPreferences.getInstance());
    }
  }

  Future<List<Activity>> getActivities() async {
    final prefs = await SharedPreferences.getInstance();
    final jsonList = prefs.getStringList(_activitiesKey);
    if (jsonList == null) return [];

    final activities = jsonList
        .map(
            (str) => Activity.fromJson(jsonDecode(str) as Map<String, dynamic>))
        .where((activity) => !RegExp(r'^hist_\d+_\d+$').hasMatch(activity.id))
        .toList()
      ..sort((a, b) => b.date.compareTo(a.date));

    if (activities.length != jsonList.length) {
      await saveActivities(activities);
    }
    return activities;
  }

  Future<void> saveActivities(List<Activity> activities) async {
    final prefs = await SharedPreferences.getInstance();
    final jsonList = activities.map((a) => jsonEncode(a.toJson())).toList();
    await prefs.setStringList(_activitiesKey, jsonList);
    await _persistIfEnabled();
  }

  Future<void> addActivity(Activity activity) async {
    final activities = await getActivities();
    activities.insert(0, activity);
    await saveActivities(activities);
  }

  Future<void> saveActivity(Activity activity) => addActivity(activity);

  Future<void> deleteActivity(String id) async {
    final activities = await getActivities();
    activities.removeWhere((activity) => activity.id == id);
    await saveActivities(activities);
  }

  Future<List<String>> getFavoriteFoods() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getStringList(_favoritesKey) ?? ['food_1', 'food_6'];
  }

  Future<void> toggleFavoriteFood(String foodId) async {
    final prefs = await SharedPreferences.getInstance();
    final favorites = await getFavoriteFoods();
    if (favorites.contains(foodId)) {
      favorites.remove(foodId);
    } else {
      favorites.add(foodId);
    }
    await prefs.setStringList(_favoritesKey, favorites);
    await _persistIfEnabled();
  }

  Future<List<Map<String, dynamic>>> getSavedMenus() async {
    final prefs = await SharedPreferences.getInstance();
    final jsonList = prefs.getStringList(_savedMenusKey) ?? [];
    return jsonList
        .map((item) => Map<String, dynamic>.from(jsonDecode(item) as Map))
        .toList();
  }

  Future<void> saveFoodMenu(Map<String, dynamic> food) async {
    final prefs = await SharedPreferences.getInstance();
    final existing = prefs.getStringList(_savedMenusKey) ?? [];
    final existingMenus = existing
        .map((item) => Map<String, dynamic>.from(jsonDecode(item) as Map))
        .toList();
    if (existingMenus.any((menu) => menu['id'] == food['id'])) return;

    existing.insert(0, jsonEncode(food));
    await prefs.setStringList(_savedMenusKey, existing);
    await _persistIfEnabled();
  }

  Future<void> deleteSavedMenu(String foodId) async {
    final prefs = await SharedPreferences.getInstance();
    final existing = prefs.getStringList(_savedMenusKey) ?? [];
    final updated = existing.where((item) {
      final menu = Map<String, dynamic>.from(jsonDecode(item) as Map);
      return menu['id'] != foodId;
    }).toList();
    await prefs.setStringList(_savedMenusKey, updated);
    await _persistIfEnabled();
  }

  Future<void> clearSavedMenus() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_savedMenusKey);
    await _persistIfEnabled();
  }
}
