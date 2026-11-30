import 'package:flutter_bloc/flutter_bloc.dart';

class CounterCubit extends Cubit<int> {
  CounterCubit() : super(0);

  void increment() => emit(state + 1);
  void reset() => emit(0);
}

sealed class TodoEvent {
  const TodoEvent();
}

final class TodoAdded extends TodoEvent {
  const TodoAdded(this.title);
  final String title;
}

final class TodosCleared extends TodoEvent {
  const TodosCleared();
}

class TodoState {
  const TodoState(this.todos);
  final List<String> todos;
  int get count => todos.length;
}

class TodoBloc extends Bloc<TodoEvent, TodoState> {
  TodoBloc() : super(const TodoState(<String>[])) {
    on<TodoAdded>((TodoAdded event, Emitter<TodoState> emit) => emit(TodoState(<String>[...state.todos, event.title])));
    on<TodosCleared>((TodosCleared event, Emitter<TodoState> emit) => emit(const TodoState(<String>[])));
  }
}
