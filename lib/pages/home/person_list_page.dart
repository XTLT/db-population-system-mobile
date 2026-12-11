import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import '../../models/person.dart';
import '../../api/api_client.dart';
import '../../api/person_api.dart';
import '../../api/batch_operation_api.dart';
import '../../services/offline_data_service.dart';
import '../../services/person_offline_store.dart';
import '../../services/connectivity_service.dart';
import '../person/person_detail_page.dart';
import '../house_build/house_build_list_page.dart';
import '../search/advanced_search_page.dart';

class PersonListPage extends StatefulWidget {
  const PersonListPage({super.key});

  @override
  State<PersonListPage> createState() => _PersonListPageState();
}

class _PersonListPageState extends State<PersonListPage> {
  final _searchController = TextEditingController();
  List<Person> _persons = [];
  bool _isLoading = false;
  String? _errorMessage;
  bool _usingOfflineData = false;
  DateTime? _offlineSavedAt;
  bool _reloadingOnline = false;
  StreamSubscription<List<ConnectivityResult>>? _connectivitySub;

  bool _isSelectionMode = false;
  Set<String> _selectedIds = {};

  String? _selectedField;
  String? _newValue;
  final _valueController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _connectivitySub = ConnectivityService()
        .onConnectivityChanged
        .listen(_onConnectivityChanged);
  }

  /// 网络恢复后自动用同一搜索词重新查在线，避免页面一直停在离线快照。
  Future<void> _onConnectivityChanged(
    List<ConnectivityResult> results,
  ) async {
    if (results.contains(ConnectivityResult.none) || _reloadingOnline) return;
    if (!_usingOfflineData) return;
    _reloadingOnline = true;
    try {
      if (!await ConnectivityService().isConnected()) return;
      if (!mounted || !_usingOfflineData) return;
      final raw = _searchController.text.trim();
      if (raw.isEmpty) {
        setState(() => _usingOfflineData = false);
        return;
      }
      await _search();
      if (!mounted || _usingOfflineData) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('网络已恢复，已切回在线查询')),
      );
    } finally {
      _reloadingOnline = false;
    }
  }

  void _toggleSelectionMode() {
    setState(() {
      _isSelectionMode = !_isSelectionMode;
      if (!_isSelectionMode) {
        _selectedIds.clear();
      }
    });
  }

  void _toggleSelection(String id) {
    setState(() {
      if (_selectedIds.contains(id)) {
        _selectedIds.remove(id);
      } else {
        _selectedIds.add(id);
      }
    });
  }

  void _batchEdit() {
    _selectedField = null;
    _newValue = null;
    _valueController.clear();

    showDialog(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          title: const Text('批量编辑'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '将修改 ${_selectedIds.length} 个选中项',
                  style: TextStyle(
                    fontSize: 14,
                    color: Colors.grey.shade600,
                  ),
                ),
                const SizedBox(height: 16),
                DropdownButtonFormField<String>(
                  value: _selectedField,
                  decoration: const InputDecoration(
                    labelText: '选择要修改的字段',
                    border: OutlineInputBorder(),
                  ),
                  items: const [
                    DropdownMenuItem(
                      value: 'is_dead',
                      child: Text('是否去世'),
                    ),
                    DropdownMenuItem(
                      value: 'dibao',
                      child: Text('低保类别'),
                    ),
                    DropdownMenuItem(
                      value: 'disability',
                      child: Text('残疾情况'),
                    ),
                    DropdownMenuItem(
                      value: 'dis_level',
                      child: Text('残疾等级'),
                    ),
                    DropdownMenuItem(
                      value: 'poor_type',
                      child: Text('贫困户类型'),
                    ),
                    DropdownMenuItem(
                      value: 'jisheng',
                      child: Text('计生情况'),
                    ),
                  ],
                  onChanged: (value) {
                    setState(() {
                      _selectedField = value;
                      _newValue = null;
                      _valueController.clear();
                    });
                  },
                ),
                const SizedBox(height: 16),
                if (_selectedField != null) _buildValueInput(setState),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            ElevatedButton(
              onPressed: _selectedField != null && _newValue != null
                  ? () => _executeBatchEdit(context)
                  : null,
              child: const Text('确定'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildValueInput(StateSetter setState) {
    if (_selectedField == 'is_dead') {
      return DropdownButtonFormField<String>(
        value: _newValue,
        decoration: const InputDecoration(
          labelText: '新值',
          border: OutlineInputBorder(),
        ),
        items: const [
          DropdownMenuItem(value: '是', child: Text('是')),
          DropdownMenuItem(value: '否', child: Text('否')),
        ],
        onChanged: (value) {
          setState(() {
            _newValue = value;
          });
        },
      );
    } else {
      return TextField(
        controller: _valueController,
        decoration: const InputDecoration(
          labelText: '新值',
          border: OutlineInputBorder(),
        ),
        onChanged: (value) {
          setState(() {
            _newValue = value.trim().isEmpty ? null : value.trim();
          });
        },
      );
    }
  }

  Future<void> _executeBatchEdit(BuildContext dialogContext) async {
    Navigator.pop(dialogContext);

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) => const Center(child: CircularProgressIndicator()),
    );

    try {
      final updates = <String, dynamic>{};
      updates[_selectedField!] = _newValue!;

      final result = await BatchOperationApi.batchUpdatePersons(
        _selectedIds.toList(),
        updates,
      );

      if (mounted) {
        Navigator.pop(context);
      }

      if (result['success'] == true && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('成功更新 ${result['updated']} 条记录')),
        );
        _toggleSelectionMode();
        _loadPersons();
      }
    } catch (e) {
      if (mounted) {
        Navigator.pop(context);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('批量更新失败: $e')),
        );
      }
    }
  }

  void _loadPersons() {
    if (_searchController.text.trim().isNotEmpty) {
      _search();
    } else {
      setState(() {
        _persons = [];
      });
    }
  }

  void _batchDelete() {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('确认删除'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '确定要删除选中的 ${_selectedIds.length} 条记录吗？',
              style: const TextStyle(fontSize: 16),
            ),
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.red.shade50,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Colors.red.shade200),
              ),
              child: Row(
                children: [
                  Icon(Icons.warning, color: Colors.red.shade700, size: 20),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '此操作不可撤销，删除后数据将无法恢复！',
                      style: TextStyle(
                        fontSize: 14,
                        color: Colors.red.shade700,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          ElevatedButton(
            onPressed: () {
              Navigator.pop(context);
              _executeBatchDelete();
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
            ),
            child: const Text('确认删除'),
          ),
        ],
      ),
    );
  }

  Future<void> _executeBatchDelete() async {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) => const Center(child: CircularProgressIndicator()),
    );

    try {
      final result = await BatchOperationApi.batchDeletePersons(
        _selectedIds.toList(),
      );

      if (mounted) {
        Navigator.pop(context);
      }

      if (result['success'] == true && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('成功删除 ${result['deleted']} 条记录')),
        );
        _toggleSelectionMode();
        _loadPersons();
      }
    } catch (e) {
      if (mounted) {
        Navigator.pop(context);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('批量删除失败: $e')),
        );
      }
    }
  }

  Future<void> _search() async {
    final raw = _searchController.text.trim();
    if (raw.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('请输入姓名、身份证号、户号或电话')),
      );
      return;
    }

    // 粘贴来的号码常带空格，先清掉再判断类型
    final input = raw.replaceAll(RegExp(r'\s'), '');

    final isIdCard = RegExp(r'^[0-9]{17}[0-9Xx]$').hasMatch(input) ||
        RegExp(r'^[0-9]{15}$').hasMatch(input);
    final isPhone = RegExp(r'^1[3-9][0-9]{9}$').hasMatch(input);
    final isNumeric = RegExp(r'^[0-9]{1,20}$').hasMatch(input);

    // 先探服务端端口（2 秒）：服务器关机时不必等 Dio 15 秒超时，
    // 直接走本机离线数据；服务端恢复后自动回到在线查询。
    final reachable = await ApiClient().isServerReachable();
    final preferOffline = !reachable;

    setState(() {
      _isLoading = true;
      _errorMessage = null;
      _persons = [];
      if (!preferOffline) _usingOfflineData = false;
    });

    if (preferOffline) {
      final offline = await _searchOffline(raw);
      if (offline == null) {
        // 服务端不可达、本机又没下载过离线数据：立刻说清楚，
        // 不要让用户干等在线请求超时。
        if (!mounted) return;
        setState(() {
          _isLoading = false;
          _persons = [];
          _usingOfflineData = false;
          _errorMessage = '服务器未连接，本机也没有离线数据。\n'
              '请联网后到“设置 → 数据管理”下载离线查询数据。';
        });
        return;
      }
      if (!mounted) return;
      setState(() {
        _persons = offline;
        _isLoading = false;
        _errorMessage = null;
        _usingOfflineData = true;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            offline.isEmpty
                ? '离线数据中未找到相关记录（下载于 ${_formatOfflineTime()}）'
                : '已使用离线数据：找到 ${offline.length} 条（下载于 ${_formatOfflineTime()}）',
          ),
        ),
      );
      return;
    }

    try {
      List<Person> results;

      if (isIdCard) {
        results = await PersonApi.searchAdvanced(
          idCard: input.toUpperCase(),
          limit: 100,
        );
      } else if (isPhone) {
        results = await PersonApi.searchAdvanced(phone: input, limit: 100);
      } else if (isNumeric) {
        results = await PersonApi.searchAdvanced(huHao: input, limit: 100);
        // 户号查不到时回退按姓名，避免纯数字姓名或未按户号登记的人查不到
        if (results.isEmpty) {
          results = await PersonApi.searchByName(raw);
        }
      } else {
        results = await PersonApi.searchByName(raw);
      }

      setState(() {
        _persons = results;
        _isLoading = false;
      });

      if (results.isNotEmpty) {
        await OfflineDataService().cachePersonList(
          results.map((p) => p.toJson()).toList(),
        );
      }

      if (results.isEmpty && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('未找到相关记录')),
        );
      }
    } catch (e) {
      // 网络不可用 / 查询失败时，优先走已下载的全量离线数据。
      final offline = await _searchOffline(raw);
      if (offline != null) {
        if (!mounted) return;
        setState(() {
          _persons = offline;
          _isLoading = false;
          _errorMessage = null;
          _usingOfflineData = true;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              offline.isEmpty
                  ? '离线数据中未找到相关记录（下载于 ${_formatOfflineTime()}）'
                  : '网络不可用，已切换到离线数据：找到 ${offline.length} 条（下载于 ${_formatOfflineTime()}）',
            ),
          ),
        );
        return;
      }

      setState(() {
        _isLoading = false;
        _errorMessage = '$e\n可到“设置 → 数据管理”下载离线查询数据，断网时也能查。';
      });

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('查询失败: $e')),
        );
      }
    }
  }

  /// 返回 null 表示本机还没有下载过离线数据；返回列表表示已用离线数据查询（可能为空）。
  ///
  /// 超时从 2 秒放宽到 10 秒：首次查询要把整包 JSON（村庄数据几 MB）
  /// 解析进内存，中低端手机 2 秒往往不够，会让“已下载离线数据”的用户
  /// 反而查不到。
  Future<List<Person>?> _searchOffline(String input) async {
    try {
      final hits = await () async {
        final info = await PersonOfflineStore.instance.info();
        if (info.isEmpty) return null;
        _offlineSavedAt = info.savedAt;
        return await PersonOfflineStore.instance.search(input);
      }()
          .timeout(const Duration(seconds: 10));
      return hits;
    } catch (_) {
      // 没有下载过、文件损坏或测试环境无存储插件，都按“没有离线数据”处理。
      return null;
    }
  }

  String _formatOfflineTime() {
    final t = _offlineSavedAt;
    if (t == null) return '时间未知';
    String two(int n) => n.toString().padLeft(2, '0');
    return '${t.year}-${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}';
  }

  /// 离线命中后也进入同一个详情页，不再单独弹只读/简易编辑层。
  Future<void> _showOfflinePerson(Person person) async {
    if ((person.idCard ?? '').isEmpty) return;
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => PersonDetailPage(
          idCard: person.idCard!,
          initialPerson: person,
          preferOffline: true,
        ),
      ),
    );
    if (!mounted) return;

    // 详情页内的修改/删除都直接落到本地快照，返回列表时按快照刷新，
    // 不能只依赖详情页 pop 的返回值（编辑后详情页本身还在栈上）。
    final idCard = (person.idCard ?? '').trim();
    final updated = await PersonOfflineStore.instance.getByIdCard(idCard);
    if (!mounted) return;
    final index = _persons.indexWhere(
      (p) => (p.idCard ?? '').trim().toUpperCase() == idCard.toUpperCase(),
    );
    if (index < 0) return;
    setState(() {
      if (updated == null) {
        _persons.removeAt(index);
      } else {
        _persons[index] = updated;
      }
    });
  }

  Future<void> _navigateToAdvancedSearch() async {
    final results = await Navigator.push<List<Person>>(
      context,
      MaterialPageRoute(
        builder: (_) => const AdvancedSearchPage(),
      ),
    );

    if (results != null && mounted) {
      setState(() {
        _persons = results;
        _isSelectionMode = false;
        _selectedIds.clear();
      });

      if (results.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('未找到符合条件的记录')),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('找到 ${results.length} 条记录')),
        );
      }
    }
  }

  @override
  void dispose() {
    _connectivitySub?.cancel();
    _searchController.dispose();
    _valueController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(_isSelectionMode ? '已选择 ${_selectedIds.length} 项' : '人员列表'),
        actions: [
          if (!_isSelectionMode)
            IconButton(
              icon: const Icon(Icons.home_work_outlined),
              onPressed: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const HouseBuildListPage()),
                );
              },
              tooltip: '宅基地建房申请',
            ),
          if (!_isSelectionMode)
            IconButton(
              icon: const Icon(Icons.tune),
              onPressed: _navigateToAdvancedSearch,
              tooltip: '高级搜索',
            ),
          if (!_isSelectionMode)
            IconButton(
              icon: const Icon(Icons.checklist),
              onPressed: _toggleSelectionMode,
              tooltip: '选择',
            ),
          if (_isSelectionMode)
            IconButton(
              icon: const Icon(Icons.close),
              onPressed: _toggleSelectionMode,
              tooltip: '取消',
            ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: TextField(
              controller: _searchController,
              decoration: InputDecoration(
                labelText: '查人',
                hintText: '姓名 / 身份证 / 户号 / 电话',
                prefixIcon: const Icon(Icons.search),
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(
                  icon: const Icon(Icons.send),
                  onPressed: _isLoading ? null : _search,
                ),
              ),
              onSubmitted: (_) => _search(),
              enabled: !_isLoading,
            ),
          ),
          if (_usingOfflineData)
            Container(
              width: double.infinity,
              margin: const EdgeInsets.symmetric(horizontal: 16),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: Colors.orange.shade50,
                border: Border.all(color: Colors.orange.shade200),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  Icon(Icons.cloud_off,
                      size: 18, color: Colors.orange.shade800),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '离线数据 · 下载于 ${_formatOfflineTime()}，可能不是最新',
                      style: TextStyle(
                          fontSize: 12, color: Colors.orange.shade900),
                    ),
                  ),
                ],
              ),
            ),
          if (_errorMessage != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Text(
                _errorMessage!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          Expanded(
            child: _isLoading
                ? const Center(child: CircularProgressIndicator())
                : _persons.isEmpty
                    ? Center(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              Icons.people_outline,
                              size: 80,
                              color: Colors.grey.shade300,
                            ),
                            const SizedBox(height: 16),
                            Text(
                              '请输入姓名进行查询',
                              style: TextStyle(
                                fontSize: 16,
                                color: Colors.grey.shade600,
                              ),
                            ),
                          ],
                        ),
                      )
                    : ListView.builder(
                        itemCount: _persons.length,
                        itemBuilder: (context, index) {
                          final person = _persons[index];
                          final personId = person.idCard ?? '';
                          final isSelected = _selectedIds.contains(personId);

                          return Card(
                            margin: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 4,
                            ),
                            child: ListTile(
                              leading: _isSelectionMode
                                  ? Checkbox(
                                      value: isSelected,
                                      onChanged: personId.isNotEmpty
                                          ? (_) => _toggleSelection(personId)
                                          : null,
                                    )
                                  : CircleAvatar(
                                      child: Text(
                                        person.name?.substring(0, 1) ?? '?',
                                        style: const TextStyle(fontSize: 20),
                                      ),
                                    ),
                              title: Text(
                                person.displayName,
                                style: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              subtitle: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const SizedBox(height: 4),
                                  Text(
                                    '身份证: ${person.idCard ?? "未知"}',
                                    style: const TextStyle(fontSize: 12),
                                  ),
                                  const SizedBox(height: 2),
                                  Row(
                                    children: [
                                      if (person.age != null)
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 8,
                                            vertical: 2,
                                          ),
                                          decoration: BoxDecoration(
                                            color: Colors.blue.shade100,
                                            borderRadius:
                                                BorderRadius.circular(12),
                                          ),
                                          child: Text(
                                            person.displayAge,
                                            style: TextStyle(
                                              fontSize: 11,
                                              color: Colors.blue.shade700,
                                            ),
                                          ),
                                        ),
                                      if (person.isDeceased) ...[
                                        const SizedBox(width: 8),
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 8,
                                            vertical: 2,
                                          ),
                                          decoration: BoxDecoration(
                                            color: Colors.red.shade100,
                                            borderRadius:
                                                BorderRadius.circular(12),
                                          ),
                                          child: Text(
                                            '已死亡',
                                            style: TextStyle(
                                              fontSize: 11,
                                              color: Colors.red.shade700,
                                            ),
                                          ),
                                        ),
                                      ],
                                      if (person.relation != null) ...[
                                        const SizedBox(width: 8),
                                        Text(
                                          '(${person.relation})',
                                          style: TextStyle(
                                            fontSize: 11,
                                            color: Colors.grey.shade600,
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ],
                              ),
                              trailing: _isSelectionMode
                                  ? null
                                  : const Icon(Icons.arrow_forward),
                              onTap: _isSelectionMode
                                  ? personId.isNotEmpty
                                      ? () => _toggleSelection(personId)
                                      : null
                                  : () {
                                      if (_usingOfflineData) {
                                        _showOfflinePerson(person);
                                        return;
                                      }
                                      if (person.idCard != null) {
                                        Navigator.push(
                                          context,
                                          MaterialPageRoute(
                                            builder: (_) => PersonDetailPage(
                                              idCard: person.idCard!,
                                            ),
                                          ),
                                        );
                                      }
                                    },
                              onLongPress:
                                  !_isSelectionMode && personId.isNotEmpty
                                      ? () {
                                          setState(() {
                                            _isSelectionMode = true;
                                            _selectedIds.add(personId);
                                          });
                                        }
                                      : null,
                            ),
                          );
                        },
                      ),
          ),
          if (_isSelectionMode && _selectedIds.isNotEmpty)
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.white,
                boxShadow: [
                  BoxShadow(color: Colors.black12, blurRadius: 4),
                ],
              ),
              child: Row(
                children: [
                  TextButton(
                    onPressed: _selectedIds.length < _persons.length
                        ? () => setState(() => _selectedIds = _persons
                            .map((p) => p.idCard ?? '')
                            .where((id) => id.isNotEmpty)
                            .toSet())
                        : null,
                    child: const Text('全选'),
                  ),
                  const Spacer(),
                  ElevatedButton.icon(
                    onPressed: _selectedIds.length > 10 ? null : _batchEdit,
                    icon: const Icon(Icons.edit),
                    label: const Text('批量编辑'),
                  ),
                  const SizedBox(width: 8),
                  ElevatedButton.icon(
                    onPressed: _batchDelete,
                    icon: const Icon(Icons.delete),
                    label: const Text('批量删除'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.red,
                      foregroundColor: Colors.white,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
