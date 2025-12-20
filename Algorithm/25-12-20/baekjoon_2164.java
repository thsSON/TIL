import java.io.BufferedReader;
import java.io.IOException;
import java.io.InputStreamReader;
import java.util.Stack;

public class baekjoon_2164 {
    public static void main(String[] args) throws NumberFormatException, IOException {
        BufferedReader br = new BufferedReader(new InputStreamReader(System.in));

        int N = Integer.parseInt(br.readLine());
        
        Stack<Integer> upStack = new Stack<>();
        Stack<Integer> downStack = new Stack<>();

        for(int i = 0; i < N; i++)
            upStack.push(N - i);

        int i = 1;
        
        while(true){
            if(upStack.size() + downStack.size() <= 1)   break;
            
            while(!upStack.isEmpty()) {
                if(i % 2 == 1){
                    upStack.pop();
                    i++;
                }
                else{
                    downStack.push(upStack.pop());
                    i++;
                }
            }
            while(!downStack.isEmpty())
                upStack.push(downStack.pop());
            
        }
        System.out.println(upStack.peek());
        
    }
}

